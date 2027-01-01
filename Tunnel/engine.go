package main

import (
    "context"
    "crypto/hmac"
    "crypto/sha256"
    "encoding/base64"
    "encoding/json"
    "errors"
    "io"
    "net"
    "net/http"
    "net/url"
    "path"
    "regexp"
    "strings"
    "sync"
    "time"

    _ "github.com/xtls/xray-core/app/dispatcher"
    _ "github.com/xtls/xray-core/app/proxyman/inbound"
    _ "github.com/xtls/xray-core/app/proxyman/outbound"
    _ "github.com/xtls/xray-core/main/json"
    _ "github.com/xtls/xray-core/proxy/vless/outbound"
    _ "github.com/xtls/xray-core/transport/internet/grpc"
    _ "github.com/xtls/xray-core/transport/internet/reality"
    _ "github.com/xtls/xray-core/transport/internet/splithttp"
    _ "github.com/xtls/xray-core/transport/internet/tcp"
    _ "github.com/xtls/xray-core/transport/internet/tls"
    _ "github.com/xtls/xray-core/transport/internet/websocket"
    _ "github.com/xtls/xray-core/transport/internet/httpupgrade"
    _ "github.com/xtls/xray-core/transport/internet/tagged/taggedimpl"
    xnet "github.com/xtls/xray-core/common/net"
    "github.com/xtls/xray-core/core"
)

type engine struct {
    ctx context.Context
    cancel context.CancelFunc
    core *core.Instance
    client *http.Client
    server *http.Server
    listener net.Listener
    secret string
    video,cookie,extension,origin string
    mediaMu sync.Mutex
    buffer *attachmentBuffer
    mu sync.Mutex
    conns map[net.Conn]bool
    closed bool
}
func openEngine(profile string) (*engine,error) {
    var n node
    if json.Unmarshal([]byte(profile),&n)!=nil || !n.valid() {return nil,errors.New("invalid profile")}
    instance,err:=core.StartInstance("json",n.config())
    if err!=nil {return nil,err}
    ctx,cancel:=context.WithCancel(context.Background())
    e:=&engine{ctx:ctx,cancel:cancel,core:instance,conns:map[net.Conn]bool{}}
    e.client=&http.Client{Transport:&http.Transport{
        DialContext:func(ctx context.Context, network,addr string)(net.Conn,error){
            // net/http may cancel a dial context once a socket is delivered.
            return e.dial(addr)
        },TLSHandshakeTimeout:8*time.Second,ResponseHeaderTimeout:15*time.Second,IdleConnTimeout:30*time.Second,
    },CheckRedirect:func(r *http.Request,via []*http.Request)error{
        if len(via)>5 || r.URL.Scheme!="https" || r.URL.User!=nil {return errors.New("redirect denied")}
        return nil
    }}
    return e,nil
}
func (e *engine) dial(addr string)(net.Conn,error){
    dest,err:=xnet.ParseDestination("tcp:"+addr)
    if err!=nil {return nil,err}
    if err:=e.ctx.Err();err!=nil{return nil,err}
    return core.Dial(e.ctx,e.core,dest)
}
func (e *engine) close(){
    e.mu.Lock()
    if e.closed { e.mu.Unlock();return }
    e.closed=true
    e.cancel()
    if e.server!=nil {e.server.Close()}
    for c:=range e.conns {c.Close()}
    e.mu.Unlock()
    e.client.CloseIdleConnections()
    if e.core!=nil {e.core.Close()}
}
func (e *engine) serve(secret string) (int,error){
    ln,err:=net.Listen("tcp4","127.0.0.1:0")
    if err!=nil{return 0,err}
    e.listener=ln;e.secret=secret
    e.server=&http.Server{Handler:e,ReadHeaderTimeout:8*time.Second,IdleTimeout:30*time.Second,MaxHeaderBytes:32<<10, ErrorLog:quietLogger()}
    go e.server.Serve(ln)
    return ln.Addr().(*net.TCPAddr).Port,nil
}
func (e *engine) ServeHTTP(w http.ResponseWriter,r *http.Request){
    if r.Method!="CONNECT" {e.media(w,r);return}
    if e.core==nil {w.WriteHeader(405);return}
    expected:="Basic "+base64.StdEncoding.EncodeToString([]byte("viva:"+e.secret))
    if !hmac.Equal([]byte(r.Header.Get("Proxy-Authorization")),[]byte(expected)) {
        w.Header().Set("Content-Length","0")
        w.Header().Set("Proxy-Authenticate","Basic realm=\"Viva\"")
        w.WriteHeader(407);return
    }
    if _,_,err:=net.SplitHostPort(r.Host);err!=nil {w.WriteHeader(400);return}
    remote,err:=e.dial(r.Host)
    if err!=nil {w.WriteHeader(502);return}
    defer remote.Close()
    conn,buf,err:=w.(http.Hijacker).Hijack()
    if err!=nil{return}
    defer conn.Close()
    e.mu.Lock()
    if e.closed {e.mu.Unlock();return}
    e.conns[conn]=true;e.mu.Unlock()
    defer func(){e.mu.Lock();delete(e.conns,conn);e.mu.Unlock()}()
    if _,err=conn.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"));err!=nil{return}
    go func(){io.Copy(remote,buf.Reader);remote.Close()}()
    io.Copy(conn,remote)
}
func (e *engine) probe() int {
    ctx,cancel:=context.WithTimeout(e.ctx,6*time.Second);defer cancel()
    req,_:=http.NewRequestWithContext(ctx,"GET","https://bbs.viva-la-vita.org/api/discussions?page%5Blimit%5D=1",nil)
    req.Header.Set("Accept","application/vnd.api+json")
    start:=time.Now()
    res,err:=e.client.Do(req)
    if err!=nil{return -1}
    defer res.Body.Close()
    if res.StatusCode!=200 || res.Request.URL.Hostname()!="bbs.viva-la-vita.org" {return -1}
    var result struct{Data []json.RawMessage}
    if json.NewDecoder(io.LimitReader(res.Body,2<<20)).Decode(&result)!=nil || result.Data==nil {return -1}
    return max(1,int(time.Since(start).Milliseconds()))
}

// AVPlayer uses a separate network stack. Expose only authenticated, per-URL
// capabilities on loopback. Never forward forum cookies or player credentials.
func (e *engine) mediaURL(raw string) string {
    u,err:=url.Parse(raw)
    if err!=nil || u.Scheme!="https" || u.Hostname()=="" || u.User!=nil {return ""}
    key:=hmac.New(sha256.New,[]byte(e.secret));key.Write([]byte(raw))
    enc:=base64.RawURLEncoding
    ext:=path.Ext(u.Path)
    if len(ext)>12 || strings.ContainsAny(ext,"?#%\\ "){ext=""}
    return "http://"+e.listener.Addr().String()+"/media/"+enc.EncodeToString(key.Sum(nil))+"/"+enc.EncodeToString([]byte(raw))+"/stream"+ext
}
var uriTag=regexp.MustCompile("URI=\"([^\"]+)\"")
func (e *engine) playlist(body string,base *url.URL) string {
    rewrite:=func(raw string)string{
        u,err:=base.Parse(raw);if err!=nil{return ""}
        return e.mediaURL(u.String())
    }
    lines:=strings.Split(body,"\n")
    for i,line:=range lines {
        line=strings.TrimSpace(line)
        if strings.HasPrefix(line,"#") {
            lines[i]=uriTag.ReplaceAllStringFunc(line,func(m string)string{return "URI=\""+rewrite(m[5:len(m)-1])+"\""})
        } else if line!="" {lines[i]=rewrite(line)}
    }
    return strings.Join(lines,"\n")
}
func (e *engine) media(w http.ResponseWriter,r *http.Request){
    if r.Method!="GET" && r.Method!="HEAD" {w.WriteHeader(405);return}
    var source string
    ext:=""
    actual:="http://"+e.listener.Addr().String()+r.URL.Path
    primary:=e.video!="" && hmac.Equal([]byte(actual),[]byte(e.videoAddress()))
    if primary {
        source=e.video; ext=e.extension
    } else {
        parts:=strings.Split(r.URL.Path,"/")
        if len(parts)!=5 || parts[1]!="media" {w.WriteHeader(404);return}
        raw,err:=base64.RawURLEncoding.DecodeString(parts[3])
        if err!=nil || !hmac.Equal([]byte(e.mediaURL(string(raw))),[]byte(actual)) {w.WriteHeader(403);return}
        source=string(raw)
    }
    req,err:=http.NewRequestWithContext(r.Context(),r.Method,source,nil)
    if err!=nil {w.WriteHeader(400);return}
    if ext==""{ext=strings.TrimPrefix(strings.ToLower(path.Ext(req.URL.Path)),".")}
    if primary && e.cookie!="" {req.Header.Set("Cookie",e.cookie)}
    req.Header.Set("Referer",e.referrer())
    req.Header.Set("User-Agent","VivaNative/1.2.7 (iOS)")
    req.Header.Set("Accept-Encoding","identity")
    if v:=r.Header.Get("Range");v!="" && ext!="m3u8" {req.Header.Set("Range",v)}
    if primary && e.cookie!="" && ext!="m3u8" && (req.Method=="HEAD" || req.Header.Get("Range")!="") {
        e.attachmentRange(w,req)
        return
    }
    res,err:=e.client.Do(req)
    if err!=nil {w.WriteHeader(502);return}
    defer res.Body.Close()
    isList:=ext=="m3u8" || strings.HasSuffix(strings.ToLower(res.Request.URL.Path),".m3u8") || strings.Contains(strings.ToLower(res.Header.Get("Content-Type")),"mpegurl")
    if isList && res.StatusCode==200 {
        b,err:=io.ReadAll(io.LimitReader(res.Body,(4<<20)+1))
        if err!=nil || len(b)>4<<20 {w.WriteHeader(502);return}
        w.Header().Set("Content-Type","application/vnd.apple.mpegurl")
        if r.Method!="HEAD" {io.WriteString(w,e.playlist(string(b),res.Request.URL))}
        return
    }
    sendVideo(w,req,res,ext)
}
