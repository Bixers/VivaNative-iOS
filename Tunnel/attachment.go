package main

import (
	"context"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

// A FoF server may return the whole attachment for every Range probe.
// Share one growing temporary file for the lifetime of this player only.
type attachmentBuffer struct {
	file              *os.File
	mime              string
	mu                sync.Mutex
	changed           chan struct{}
	length, available int64
	finished          bool
	err               error
}

func (b *attachmentBuffer) Write(data []byte) (int, error) {
	n, err := b.file.Write(data)
	b.mu.Lock()
	b.available += int64(n)
	close(b.changed)
	b.changed = make(chan struct{})
	b.mu.Unlock()
	return n, err
}

func (b *attachmentBuffer) fill(ctx context.Context, body io.ReadCloser) {
	_, err := io.Copy(b, body)
	body.Close()
	b.mu.Lock()
	if b.length > 0 && b.available != b.length && err == nil {
		err = io.ErrUnexpectedEOF
	}
	if b.length <= 0 {
		b.length = b.available
	}
	b.finished = true
	b.err = err
	close(b.changed)
	b.mu.Unlock()
	<-ctx.Done()
	b.file.Close()
	// On iOS the file is unlinked immediately after opening it.
	os.Remove(b.file.Name())
}

type attachmentReader struct {
	*attachmentBuffer
	ctx context.Context
}

func (r attachmentReader) waitFor(offset int64) (int64, error) {
	for {
		r.mu.Lock()
		ready := (offset < 0 && r.length > 0) || (offset >= 0 && r.available >= offset)
		done, ch, size, err := r.finished, r.changed, r.length, r.err
		r.mu.Unlock()
		if ready || done {
			return size, err
		}
		select {
		case <-r.ctx.Done():
			return 0, r.ctx.Err()
		case <-ch:
		}
	}
}
func (r attachmentReader) ReadAt(p []byte, off int64) (int, error) {
	if _, err := r.waitFor(off + int64(len(p))); err != nil {
		return 0, err
	}
	return r.file.ReadAt(p, off)
}
func (b *attachmentBuffer) serve(w http.ResponseWriter, req *http.Request) {
	reader := attachmentReader{b, req.Context()}
	size, err := reader.waitFor(-1)
	if err != nil || size <= 0 {
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	w.Header().Set("Content-Type", b.mime)
	w.Header().Set("Cache-Control", "no-store")
	http.ServeContent(w, req, "video", time.Time{}, io.NewSectionReader(reader, 0, size))
}

// Retain the upstream transfer across AVPlayer probes. When the origin
// supports ranges, forward its partial responses directly without spooling.
func (e *engine) attachmentRange(w http.ResponseWriter, req *http.Request) {
	e.mediaMu.Lock()
	if b := e.buffer; b != nil {
		e.mediaMu.Unlock()
		b.serve(w, req)
		return
	}
	upstream := req.Clone(e.ctx)
	if req.Method == "HEAD" {
		upstream.Method = "GET"
		upstream.Header.Set("Range", "bytes=0-1")
	}
	res, err := e.client.Do(upstream)
	if err != nil {
		e.mediaMu.Unlock()
		w.WriteHeader(http.StatusBadGateway)
		return
	}
	normalizeVideoType(res, e.extension)
	if req.Method == "HEAD" && res.StatusCode == 206 {
		if _, total, ok := strings.Cut(res.Header.Get("Content-Range"), "/"); ok {
			if n, parseErr := strconv.ParseInt(total, 10, 64); parseErr == nil && n > 0 {
				e.mediaMu.Unlock()
				res.Body.Close()
				w.Header().Set("Content-Type", res.Header.Get("Content-Type"))
				w.Header().Set("Content-Length", total)
				w.Header().Set("Accept-Ranges", "bytes")
				w.WriteHeader(http.StatusOK)
				return
			}
		}
	}
	if res.StatusCode == 200 && isVideoResponse(res) {
		file, err := os.CreateTemp("", "viva-play-*")
		if err == nil {
			os.Remove(file.Name())
			b := &attachmentBuffer{file: file, mime: res.Header.Get("Content-Type"), length: res.ContentLength, changed: make(chan struct{})}
			e.buffer = b
			e.mediaMu.Unlock()
			go b.fill(e.ctx, res.Body)
			b.serve(w, req)
			return
		}
	}
	e.mediaMu.Unlock()
	defer res.Body.Close()
	sendVideo(w, req, res, e.extension)
}
