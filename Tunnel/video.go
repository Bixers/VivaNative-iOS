package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

var simulatorVideo func(string) http.RoundTripper

// A separate listener owns exactly one clip. Only its first forum request may
// receive the attachment session. Redirects and child playlist URLs never do.
func videoEngine(raw, cookie, ext string, transport http.RoundTripper) (*engine, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil {
		return nil, errors.New("invalid video URL")
	}
	if cookie != "" && ((u.Hostname() != "bbs.viva-la-vita.org" && u.Hostname() != "bbs2.viva-la-vita.org") || (u.Port() != "" && u.Port() != "443") || !strings.HasPrefix(u.Path, "/api/fof/download/")) {
		return nil, errors.New("invalid session origin")
	}
	switch ext {
	case "mp4", "m4v", "mov", "webm", "m3u8", "mkv", "ogv", "avi", "mpeg", "mpg", "3gp":
	default:
		ext = "mp4"
	}
	if simulatorVideo != nil && transport == nil {
		transport = simulatorVideo(raw)
	}
	if transport == nil {
		transport = &http.Transport{TLSHandshakeTimeout: 15 * time.Second, ResponseHeaderTimeout: 45 * time.Second, IdleConnTimeout: 15 * time.Second}
	}
	ctx, cancel := context.WithCancel(context.Background())
	e := &engine{ctx: ctx, cancel: cancel, video: raw, cookie: cookie, extension: ext, conns: map[net.Conn]bool{}}
	if cookie != "" {
		e.origin = "https://" + u.Host + "/"
	}
	e.client = &http.Client{Transport: transport, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		r.Header.Del("Cookie")
		r.Header.Del("Authorization")
		r.Header.Set("Referer", e.referrer())
		if len(via) > 5 || r.URL.Scheme != "https" || r.URL.User != nil {
			return errors.New("redirect denied")
		}
		return nil
	}}
	return e, nil
}
func (e *engine) setOrigin(raw string) {
	if u, err := url.Parse(raw); err == nil && u.Scheme == "https" && u.Hostname() != "" && u.User == nil && e.cookie == "" {
		e.origin = "https://" + u.Host + "/"
	}
}
func (e *engine) referrer() string {
	if e.origin != "" {
		return e.origin
	}
	return "https://bbs.viva-la-vita.org/"
}
func (e *engine) videoAddress() string {
	mac := hmac.New(sha256.New, []byte(e.secret))
	mac.Write([]byte("video:" + e.video))
	return "http://" + e.listener.Addr().String() + "/clip/" + base64.RawURLEncoding.EncodeToString(mac.Sum(nil)) + "/video." + e.extension
}

func isVideoResponse(res *http.Response) bool {
	mime := strings.ToLower(res.Header.Get("Content-Type"))
	return !strings.HasPrefix(mime, "text/html") && !strings.Contains(mime, "application/json")
}

func normalizeVideoType(res *http.Response, ext string) {
	mime := strings.ToLower(res.Header.Get("Content-Type"))
	if mime == "" || strings.HasPrefix(mime, "application/octet-stream") || strings.HasPrefix(mime, "binary/") || strings.Contains(mime, "download") {
		if m := map[string]string{"mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm", "ts": "video/mp2t", "m4s": "video/iso.segment", "mkv": "video/x-matroska", "avi": "video/x-msvideo", "ogv": "video/ogg", "3gp": "video/3gpp", "mpeg": "video/mpeg", "mpg": "video/mpeg"}[ext]; m != "" {
			res.Header.Set("Content-Type", m)
		}
	}
}

func sendVideo(w http.ResponseWriter, req *http.Request, res *http.Response, ext string) {
	if !isVideoResponse(res) {
		w.WriteHeader(502)
		return
	}
	normalizeVideoType(res, ext)
	for _, k := range []string{"Content-Type", "Content-Range", "Content-Length", "Accept-Ranges", "ETag", "Last-Modified"} {
		if v := res.Header.Get(k); v != "" {
			w.Header().Set(k, v)
		}
	}
	n := res.ContentLength
	if res.StatusCode == 200 && n > 0 {
		w.Header().Set("Content-Length", strconv.FormatInt(n, 10))
		w.Header().Set("Accept-Ranges", "bytes")
		if value := req.Header.Get("Range"); strings.HasPrefix(value, "bytes=") && req.Method == "GET" {
			a, b, ok := strings.Cut(strings.TrimPrefix(value, "bytes="), "-")
			start, err := strconv.ParseInt(a, 10, 64)
			end := n - 1
			if ok && err == nil && start >= 0 && start < n {
				if b != "" {
					if v, er := strconv.ParseInt(b, 10, 64); er == nil && v >= start && v < n {
						end = v
					}
				}
				if _, err = io.CopyN(io.Discard, res.Body, start); err != nil {
					w.Header().Del("Content-Length")
					w.WriteHeader(502)
					return
				}
				w.Header().Set("Content-Length", strconv.FormatInt(end-start+1, 10))
				w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, n))
				w.WriteHeader(206)
				io.CopyN(w, res.Body, end-start+1)
				return
			}
			if start >= n && err == nil {
				w.Header().Del("Content-Length")
				w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", n))
				w.WriteHeader(416)
				return
			}
		}
	}
	w.WriteHeader(res.StatusCode)
	if req.Method != "HEAD" {
		io.Copy(w, res.Body)
	}
}
