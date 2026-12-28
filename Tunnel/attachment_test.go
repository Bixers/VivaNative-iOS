package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestForcedDownloadRangesReuseOneTransfer(t *testing.T) {
	for _, length := range []int64{10, -1} {
		hits := 0
		e, err := videoEngine("https://bbs.viva-la-vita.org/api/fof/download/uuid/1/check", "a=1", "mp4", transportFunc(func(r *http.Request) (*http.Response, error) {
			hits++
			return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/force-download", "application/octet-stream", "application/download"}, "Content-Disposition": {"attachment; filename=example.mp4"}}, Body: io.NopCloser(strings.NewReader("0123456789")), ContentLength: length, Request: r}, nil
		}))
		if err != nil {
			t.Fatal(err)
		}
		defer e.close()
		if _, err = e.serve(strings.Repeat("b", 32)); err != nil {
			t.Fatal(err)
		}
		for _, tc := range [][2]string{{"bytes=0-1", "01"}, {"bytes=6-", "6789"}, {"bytes=1-4", "1234"}} {
			w := httptest.NewRecorder()
			r := httptest.NewRequest("GET", e.videoAddress(), nil)
			r.Header.Set("Range", tc[0])
			e.ServeHTTP(w, r)
			if w.Code != 206 || w.Body.String() != tc[1] || w.Header().Get("Content-Type") != "video/mp4" || w.Header().Get("Content-Disposition") != "" {
				t.Fatalf("length=%d %s: %d %v %q", length, tc[0], w.Code, w.Header(), w.Body.String())
			}
		}
		if hits != 1 {
			t.Fatalf("expected a single transfer, got %d", hits)
		}
	}
}

func TestAttachmentStartsBeforeTransferFinishes(t *testing.T) {
	reader, writer := io.Pipe()
	defer writer.Close()
	tr := transportFunc(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/force-download"}}, ContentLength: 10, Body: reader, Request: r}, nil
	})
	e, err := videoEngine("https://bbs.viva-la-vita.org/api/fof/download/uuid/1/check", "a=1", "mp4", tr)
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	if _, err = e.serve(strings.Repeat("c", 32)); err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest("GET", e.videoAddress(), nil)
	req.Header.Set("Range", "bytes=0-1")
	done := make(chan struct{})
	go func() { e.ServeHTTP(w, req); close(done) }()
	go writer.Write([]byte("12"))
	select {
	case <-done:
		if w.Code != 206 || w.Body.String() != "12" {
			t.Fatal(w.Code, w.Body.String())
		}
	case <-time.After(3 * time.Second):
		t.Fatal("probe blocked on the rest of the video")
	}
}

func TestForcedDownloadPartialResponse(t *testing.T) {
	tr := transportFunc(func(r *http.Request) (*http.Response, error) {
		recorder := httptest.NewRecorder()
		recorder.Header().Set("Content-Type", "application/force-download")
		recorder.Header().Set("Content-Disposition", "attachment; filename=example.mp4")
		http.ServeContent(recorder, r, "example.mp4", time.Time{}, strings.NewReader("0123456789"))
		res := recorder.Result()
		res.Request = r
		return res, nil
	})
	e, err := videoEngine("https://bbs.viva-la-vita.org/api/fof/download/uuid/1/check", "a=1", "mp4", tr)
	if err != nil {
		t.Fatal(err)
	}
	defer e.close()
	if _, err = e.serve(strings.Repeat("c", 32)); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		method, span string
		status       int
		body         string
	}{{"HEAD", "", 200, ""}, {"GET", "bytes=7-9", 206, "789"}, {"GET", "", 200, "0123456789"}} {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(tc.method, e.videoAddress(), nil)
		if tc.span != "" {
			req.Header.Set("Range", tc.span)
		}
		e.ServeHTTP(w, req)
		if w.Code != tc.status || w.Body.String() != tc.body || w.Header().Get("Content-Type") != "video/mp4" || w.Header().Get("Content-Disposition") != "" || (tc.method == "HEAD" && w.Header().Get("Content-Length") != "10") {
			t.Fatal(w.Code, w.Body.String(), w.Header())
		}
	}
}
