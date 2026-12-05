package main

import (
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"strconv"
	"sync"
	"time"
)

const (
	defaultClientQueue   = 64
	clientWriteTimeout   = 15 * time.Second
	defaultReconnectWait = 2 * time.Second
	configAttempts       = 12
)

// Config is one gateway instance. Every field has a safe default in
// NewGateway; UCI and flags only override what the operator needs.
type Config struct {
	Connection   string // "usb" (default) or "wifi"
	Device       string
	Baud         int
	Host         string
	DevicePort   int
	Listen       string
	Port         int
	StatusListen string
	StatusPort   int
	MaxFrame     int
	Reconnect    time.Duration
	ClientQueue  int
	Version      string

	// DisableConfig suppresses the gateway's own want_config request. Tests
	// use it because their upstream is a synchronous pipe with no reader.
	DisableConfig bool
}

// Gateway exposes one Meshtastic node (USB serial or Wi-Fi TCP) as a clean
// TCP Stream API on the LAN. It is deliberately a modem, not a relay: it never parses Soty
// envelopes, never decrypts and never stores payloads. Only one API client is
// served at a time, mirroring a Meshtastic node's own TCP server.
type Gateway struct {
	cfg  Config
	log  *log.Logger
	open func() (io.ReadWriteCloser, error)

	ready     chan struct{}
	readyOnce sync.Once
	addr      net.Addr

	mu       sync.Mutex
	upstream io.ReadWriteCloser
	client   *gwClient
	writeMu  sync.Mutex
	stats    *gatewayStats
}

func NewGateway(cfg Config, logger *log.Logger) *Gateway {
	if cfg.Connection == "" {
		cfg.Connection = "usb"
	}
	if cfg.Device == "" {
		cfg.Device = "/dev/ttyACM0"
	}
	if cfg.Host == "" {
		cfg.Host = "127.0.0.1"
	}
	if cfg.DevicePort == 0 {
		cfg.DevicePort = 4403
	}
	if cfg.Baud == 0 {
		cfg.Baud = 115200
	}
	if cfg.Listen == "" {
		cfg.Listen = "0.0.0.0"
	}
	if cfg.MaxFrame <= 0 || cfg.MaxFrame > maxWireFrame {
		cfg.MaxFrame = defaultMaxFrameBytes
	}
	if cfg.Reconnect <= 0 {
		cfg.Reconnect = defaultReconnectWait
	}
	if cfg.ClientQueue <= 0 {
		cfg.ClientQueue = defaultClientQueue
	}
	if logger == nil {
		logger = log.Default()
	}
	g := &Gateway{
		cfg:   cfg,
		log:   logger,
		ready: make(chan struct{}),
	}
	if cfg.Connection == "wifi" {
		endpoint := net.JoinHostPort(cfg.Host, strconv.Itoa(cfg.DevicePort))
		g.open = func() (io.ReadWriteCloser, error) {
			conn, err := net.DialTimeout("tcp", endpoint, 5*time.Second)
			if err != nil {
				return nil, err
			}
			if tcp, ok := conn.(*net.TCPConn); ok {
				_ = tcp.SetNoDelay(true)
			}
			return conn, nil
		}
	} else {
		g.open = func() (io.ReadWriteCloser, error) {
			return openSerial(cfg.Device, cfg.Baud)
		}
	}
	g.stats = newGatewayStats(cfg.Version, cfg.Connection, g.describe())
	return g
}

// Ready is closed once the TCP listener is bound.
func (g *Gateway) Ready() <-chan struct{} { return g.ready }

// describe names the upstream for logs and the status panel.
func (g *Gateway) describe() string {
	if g.cfg.Connection == "wifi" {
		return "wifi " + net.JoinHostPort(g.cfg.Host, strconv.Itoa(g.cfg.DevicePort))
	}
	return "usb " + g.cfg.Device
}

// Addr reports the bound listener address after Ready.
func (g *Gateway) Addr() net.Addr {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.addr
}

// Run serves until ctx is cancelled or the listener fails. A missing or
// resetting device is not fatal: the upstream loop retries with backoff and
// keeps the TCP listener available.
func (g *Gateway) Run(ctx context.Context) error {
	addr := net.JoinHostPort(g.cfg.Listen, strconv.Itoa(g.cfg.Port))
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	defer ln.Close()

	g.mu.Lock()
	g.addr = ln.Addr()
	g.mu.Unlock()
	g.readyOnce.Do(func() { close(g.ready) })
	g.log.Printf("listening on %s with %s", ln.Addr(), g.describe())

	if g.cfg.StatusPort > 0 {
		statusAddr := net.JoinHostPort(
			g.cfg.StatusListen,
			strconv.Itoa(g.cfg.StatusPort),
		)
		statusServer := &http.Server{
			Addr:              statusAddr,
			Handler:           g.stats.statusHandler(),
			ReadHeaderTimeout: 5 * time.Second,
		}
		go func() {
			if err := statusServer.ListenAndServe(); err != nil &&
				!errors.Is(err, http.ErrServerClosed) {
				g.log.Printf("status server: %v", err)
			}
		}()
		go func() {
			<-ctx.Done()
			shutdown, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			_ = statusServer.Shutdown(shutdown)
		}()
		g.log.Printf("status on http://%s/status", statusAddr)
	}

	go func() {
		<-ctx.Done()
		_ = ln.Close()
		g.closeClient()
	}()
	go g.upstreamLoop(ctx)

	for {
		conn, err := ln.Accept()
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			var netErr net.Error
			if errors.As(err, &netErr) && netErr.Timeout() {
				continue
			}
			return err
		}
		g.attach(conn)
	}
}

func (g *Gateway) attach(conn net.Conn) {
	c := newGWClient(conn, g.cfg.ClientQueue)

	g.mu.Lock()
	if g.client != nil {
		g.mu.Unlock()
		g.log.Printf("rejecting %s: another client is connected", conn.RemoteAddr())
		_ = conn.Close()
		return
	}
	g.client = c
	g.mu.Unlock()
	g.stats.setClient(true)

	g.log.Printf("client %s connected", conn.RemoteAddr())
	go c.writeLoop(g.log, g.cfg.MaxFrame)
	go g.readClient(c)
}

func (g *Gateway) readClient(c *gwClient) {
	fr := NewFrameReader(c.conn, g.cfg.MaxFrame)
	for {
		payload, err := fr.ReadFrame()
		if err != nil {
			break
		}
		if err := g.writeUpstream(payload); err != nil {
			g.log.Printf("client %s: %v", c.conn.RemoteAddr(), err)
			break
		}
	}
	g.detach(c)
}

func (g *Gateway) writeUpstream(payload []byte) error {
	g.mu.Lock()
	s := g.upstream
	g.mu.Unlock()
	if s == nil {
		return errSerialUnavailable
	}

	g.writeMu.Lock()
	defer g.writeMu.Unlock()
	if err := WriteFrame(s, payload, g.cfg.MaxFrame); err != nil {
		g.stats.fail(err)
		return err
	}
	g.stats.observeToRadio(payload)
	return nil
}

func (g *Gateway) upstreamLoop(ctx context.Context) {
	for {
		if ctx.Err() != nil {
			return
		}

		s, err := g.open()
		if err != nil {
			g.stats.fail(err)
			g.log.Printf("upstream open %s: %v (retry in %s)", g.describe(), err, g.cfg.Reconnect)
			if !sleepContext(ctx, g.cfg.Reconnect) {
				return
			}
			continue
		}

		g.mu.Lock()
		g.upstream = s
		g.mu.Unlock()
		g.stats.setUpstream(true)
		g.log.Printf("upstream %s open", g.describe())
		upstreamCtx, cancelUpstream := context.WithCancel(ctx)
		if !g.cfg.DisableConfig {
			go g.configLoop(upstreamCtx, s)
		}

		fr := NewFrameReader(s, g.cfg.MaxFrame)
		for {
			payload, err := fr.ReadFrame()
			if err != nil {
				if ctx.Err() == nil {
					g.stats.fail(err)
					g.log.Printf("upstream read: %v", err)
				}
				break
			}
			g.stats.observeFromRadio(payload)
			g.broadcast(payload)
		}

		g.mu.Lock()
		if g.upstream == s {
			g.upstream = nil
		}
		g.mu.Unlock()
		cancelUpstream()
		g.stats.setUpstream(false)
		_ = s.Close()

		// The device may have rebooted, so its Stream API state (config
		// cursor, packet ids) is gone. Force the client to reconnect and ask
		// for a fresh config instead of feeding it stale state.
		g.closeClient()

		if !sleepContext(ctx, g.cfg.Reconnect) {
			return
		}
	}
}

// configLoop asks the node for metadata until it answers. A node that is
// still booting at open time would otherwise leave the panel's device card
// empty forever; the request is cheap and stops as soon as my_info or
// metadata arrives.
func (g *Gateway) configLoop(ctx context.Context, s io.ReadWriteCloser) {
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()
	attempts := 0
	for {
		if g.stats.deviceKnown() {
			g.log.Printf("device metadata received from %s", g.describe())
			return
		}
		if attempts >= configAttempts {
			g.log.Printf("device metadata: %s did not answer %d requests", g.describe(), attempts)
			return
		}
		attempts++
		id := uint32(time.Now().UnixNano() & 0x7FFFFFFF)
		if id == 0 {
			id = 1
		}
		g.writeMu.Lock()
		err := WriteFrame(s, encodeWantConfig(id), g.cfg.MaxFrame)
		g.writeMu.Unlock()
		if err != nil {
			g.stats.fail(err)
			g.log.Printf("want_config: %v", err)
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (g *Gateway) broadcast(payload []byte) {
	g.mu.Lock()
	c := g.client
	g.mu.Unlock()
	if c == nil {
		return
	}
	if !c.enqueue(payload) {
		g.log.Printf("client %s is not consuming frames; disconnecting", c.conn.RemoteAddr())
		g.forceDetach(c)
	}
}

func (g *Gateway) detach(c *gwClient) {
	g.forceDetach(c)
	g.stats.setClient(false)
	g.log.Printf("client %s disconnected", c.conn.RemoteAddr())
}

func (g *Gateway) forceDetach(c *gwClient) {
	g.mu.Lock()
	if g.client == c {
		g.client = nil
	}
	g.mu.Unlock()
	c.close()
}

func (g *Gateway) closeClient() {
	g.mu.Lock()
	c := g.client
	g.client = nil
	g.mu.Unlock()
	if c != nil {
		g.stats.setClient(false)
		c.close()
		g.log.Printf("client %s disconnected", c.conn.RemoteAddr())
	}
}

// gwClient decouples the upstream reader from a slow TCP peer. When the queue is
// full the peer is dropped instead of blocking the radio or growing memory.
type gwClient struct {
	conn net.Conn
	out  chan []byte
	done chan struct{}
	once sync.Once
}

func newGWClient(conn net.Conn, queue int) *gwClient {
	return &gwClient{
		conn: conn,
		out:  make(chan []byte, queue),
		done: make(chan struct{}),
	}
}

func (c *gwClient) enqueue(payload []byte) bool {
	select {
	case <-c.done:
		return false
	default:
	}
	select {
	case c.out <- payload:
		return true
	case <-c.done:
		return false
	default:
		return false
	}
}

func (c *gwClient) close() {
	c.once.Do(func() {
		close(c.done)
		_ = c.conn.Close()
	})
}

func (c *gwClient) writeLoop(logger *log.Logger, max int) {
	for {
		select {
		case <-c.done:
			return
		case payload := <-c.out:
			_ = c.conn.SetWriteDeadline(time.Now().Add(clientWriteTimeout))
			if err := WriteFrame(c.conn, payload, max); err != nil {
				logger.Printf("client %s write: %v", c.conn.RemoteAddr(), err)
				c.close()
				return
			}
		}
	}
}

func sleepContext(ctx context.Context, d time.Duration) bool {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}
