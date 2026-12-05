package main

import (
	"fmt"
	"os"
	"syscall"
	"unsafe"
)

// serialPort is a raw Linux tty carrying the Meshtastic USB CDC stream.
type serialPort struct {
	f *os.File
}

// openSerial opens a serial device and puts it in raw 8N1 mode. On a CDC ACM
// device the baud rate is nominal, but setting it keeps real UART boards
// working. O_NOCTTY prevents the process from acquiring a controlling terminal
// if it is ever started from an interactive shell.
func openSerial(device string, baud int) (*serialPort, error) {
	f, err := os.OpenFile(device, os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		return nil, err
	}
	if err := configureSerial(f.Fd(), baud); err != nil {
		_ = f.Close()
		return nil, err
	}
	return &serialPort{f: f}, nil
}

func (p *serialPort) Read(b []byte) (int, error)  { return p.f.Read(b) }
func (p *serialPort) Write(b []byte) (int, error) { return p.f.Write(b) }
func (p *serialPort) Close() error                { return p.f.Close() }

func configureSerial(fd uintptr, baud int) error {
	speed, ok := baudConstant(baud)
	if !ok {
		return fmt.Errorf("unsupported baud rate %d", baud)
	}
	var t syscall.Termios
	if err := ioctl(fd, syscall.TCGETS, unsafe.Pointer(&t)); err != nil {
		return fmt.Errorf("TCGETS: %w", err)
	}

	// cfmakeraw, then CREAD|CLOCAL and the requested speed.
	t.Iflag &^= syscall.IGNBRK | syscall.BRKINT | syscall.PARMRK |
		syscall.ISTRIP | syscall.INLCR | syscall.IGNCR | syscall.ICRNL |
		syscall.IXON
	t.Oflag &^= syscall.OPOST
	t.Lflag &^= syscall.ECHO | syscall.ECHONL | syscall.ICANON |
		syscall.ISIG | syscall.IEXTEN
	t.Cflag &^= syscall.CSIZE | syscall.PARENB
	t.Cflag |= syscall.CS8 | syscall.CREAD | syscall.CLOCAL | speed
	t.Cc[syscall.VMIN] = 1
	t.Cc[syscall.VTIME] = 0

	if err := ioctl(fd, syscall.TCSETS, unsafe.Pointer(&t)); err != nil {
		return fmt.Errorf("TCSETS: %w", err)
	}
	return nil
}

func ioctl(fd, req uintptr, arg unsafe.Pointer) error {
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, req, uintptr(arg))
	if errno != 0 {
		return errno
	}
	return nil
}

func baudConstant(baud int) (uint32, bool) {
	switch baud {
	case 9600:
		return syscall.B9600, true
	case 19200:
		return syscall.B19200, true
	case 38400:
		return syscall.B38400, true
	case 57600:
		return syscall.B57600, true
	case 115200:
		return syscall.B115200, true
	case 230400:
		return syscall.B230400, true
	case 460800:
		return syscall.B460800, true
	case 921600:
		return syscall.B921600, true
	default:
		return 0, false
	}
}
