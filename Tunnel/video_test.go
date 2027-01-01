package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type transportFunc func(*http.Request) (*http.Response, error)

func (f transportFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestVideoRangeRedirectAndScope(t *testing.T) {
	const url = "https://bbs.viva-la-vita.org/api/fof/download/file/1/test"
	tr := transportFunc(func(r *http.Request) (*http.Response, error) {
		if r.Header.Get("Range") != "bytes=2-5" {
			t.Error("missing range")
		}
		if r.URL.Host == "bbs.viva-la-vita.org" {
			if r.Header.Get("Cookie") != "a=1" {
				t.Error("missing session")
			}
			return &http.Response{StatusCode: 302, Header: http.Header{"Location": {"https://cdn.example/film"}}, Body: http.NoBody, Request: r}, nil
		}
		if r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "" {
			t.Error("credentials forwarded")
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/octet-stream"}}, Body: io.NopCloser(strings.NewReader("abcdefghij")), ContentLength: 10, Request: r}, nil
	})
	e, err := videoEngine(url, "a=1", "mp4", tr)
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	if _, err = e.serve(strings.Repeat("a", 32)); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest("GET", e.videoAddress(), nil)
	req.Header.Set("Range", "bytes=2-5")
	w := httptest.NewRecorder()
	e.ServeHTTP(w, req)
	if w.Code != 206 || w.Body.String() != "cdef" || w.Header().Get("Content-Range") != "bytes 2-5/10" || w.Header().Get("Content-Type") != "video/mp4" {
		t.Fatal(w.Code, w.Header(), w.Body.String())
	}
	w = httptest.NewRecorder()
	e.ServeHTTP(w, httptest.NewRequest("GET", "http://localhost/clip/wrong/video.mp4", nil))
	if w.Code == 200 {
		t.Fatal("unauthenticated video")
	}
	if _, err := videoEngine("https://cdn.example/film", "a=1", "mp4", tr); err == nil {
		t.Fatal("foreign cookies")
	}
}
func TestMirrorAttachmentOrigin(t *testing.T) {
	const host = "https://bbs2.viva-la-vita.org/"
	e, err := videoEngine(host+"api/fof/download/file/1/test", "session=example", "mp4", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	if e.referrer() != host {
		t.Fatal("wrong mirror referrer")
	}
	for _, u := range []string{host + "assets/a.mp4", "https://bbs2.viva-la-vita.org.example/api/fof/download/id", "https://bbs2.viva-la-vita.org:8443/api/fof/download/id"} {
		if _, err := videoEngine(u, "session=example", "mp4", nil); err == nil {
			t.Fatal("incorrect cookie scope")
		}
	}
}

func TestPlaylistLocalSegmentsAndKeys(t *testing.T) {
	e, err := videoEngine("https://cdn.example/catalog/main.m3u8", "", "m3u8", transportFunc(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/vnd.apple.mpegurl"}}, Body: io.NopCloser(strings.NewReader("#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\nchunk.m4s\n#EXT-X-ENDLIST")), Request: r}, nil
	}))
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	if _, err = e.serve(strings.Repeat("a", 32)); err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	e.ServeHTTP(w, httptest.NewRequest("GET", e.videoAddress(), nil))
	if w.Code != 200 || strings.Count(w.Body.String(), "http://127.0.0.1:") != 2 || !strings.Contains(w.Body.String(), "stream.m4s") {
		t.Fatal(w.Body.String())
	}
}
