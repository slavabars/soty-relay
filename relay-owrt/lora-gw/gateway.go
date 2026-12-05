package main

import (
	"context"
	"errors"
	"io"
	"log"
	"net"
	"strconv"
	"sync"
	"time"
)

const (
	defaultClientQueue   = 64
	clientWriteTimeout   = 15 * time.Second
	defaultReconnectWait = 2 * time.Second
)

// Config is one gateway instance. Every field has a safe default in
// NewGateway; UCI and flags only override what the operator needs.
type Config struct {
	Device      string
	Baud        int
	Listen      string
	Port        int
	MaxFrame    int
	Reconnect   time.Duration
	ClientQueue int
}

// Gateway exposes one USB-attached Meshtastic node as a clean TCP Stream API
// on the LAN. It is deliberately a modem, not a relay: it never parses Soty
// envelopes, never decrypts and never stores payloads. Only one API client is
// served at a time, mirroring a Meshtastic node's own TCP server.
type Gateway struct {
	cfg  Config
	log  *log.Logger
	open func() (io.ReadWriteCloser, error)

	ready     chan struct{}
	readyOnce sync.Once
	addr      net.Addr

	mu      sync.Mutex
	serial  io.ReadWriteCloser
	client  *gwClient
	writeMu sync.Mutex
}

func NewGateway(cfg Config, logger *log.Logger) *Gateway {
	if cfg.Device == "" {
		cfg.Device = "/dev/ttyACM0"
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
	g.open = func() (io.ReadWriteCloser, error) {
		return openSerial(cfg.Device, cfg.Baud)
	}
	return g
}

// Ready is closed once the TCP listener is bound.
func (g *Gateway) Ready() <-chan struct{} { return g.ready }

// Addr reports the bound listener address after Ready.
func (g *Gateway) Addr() net.Addr {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.addr
}

// Run serves until ctx is cancelled or the listener fails. A missing or
// resetting USB device is not fatal: the serial loop retries with backoff and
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
	g.log.Printf("listening on %s with %s", ln.Addr(), g.cfg.Device)

	go func() {
		<-ctx.Done()
		_ = ln.Close()
		g.closeClient()
	}()
	go g.serialLoop(ctx)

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
		if err := g.writeSerial(payload); err != nil {
			g.log.Printf("client %s: %v", c.conn.RemoteAddr(), err)
			break
		}
	}
	g.detach(c)
}

func (g *Gateway) writeSerial(payload []byte) error {
	g.mu.Lock()
	s := g.serial
	g.mu.Unlock()
	if s == nil {
		return errSerialUnavailable
	}

	g.writeMu.Lock()
	defer g.writeMu.Unlock()
	return WriteFrame(s, payload, g.cfg.MaxFrame)
}

func (g *Gateway) serialLoop(ctx context.Context) {
	for {
		if ctx.Err() != nil {
			return
		}

		s, err := g.open()
		if err != nil {
			g.log.Printf("serial open %s: %v (retry in %s)", g.cfg.Device, err, g.cfg.Reconnect)
			if !sleepContext(ctx, g.cfg.Reconnect) {
				return
			}
			continue
		}

		g.mu.Lock()
		g.serial = s
		g.mu.Unlock()
		g.log.Printf("serial %s open", g.cfg.Device)

		fr := NewFrameReader(s, g.cfg.MaxFrame)
		for {
			payload, err := fr.ReadFrame()
			if err != nil {
				if ctx.Err() == nil {
					g.log.Printf("serial read: %v", err)
				}
				break
			}
			g.broadcast(payload)
		}

		g.mu.Lock()
		if g.serial == s {
			g.serial = nil
		}
		g.mu.Unlock()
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
		c.close()
		g.log.Printf("client %s disconnected", c.conn.RemoteAddr())
	}
}

// gwClient decouples the serial reader from a slow TCP peer. When the queue is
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
