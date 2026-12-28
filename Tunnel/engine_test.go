package main

import (
    "bufio"
    "encoding/base64"
    "fmt"
    "io"
    "net"
    "net/http"
    "strings"
    "testing"
    "time"
)
const exampleID="123e4567-e89b-42d3-a456-426614174000"
func TestImports(t *testing.T){
    link:="vless://"+exampleID+"@example.test:443?security=tls&type=ws&host=edge.test&path=%2Fws#Test"
    for _,s:=range []string{link,base64.RawURLEncoding.EncodeToString([]byte("trojan://ignore\n"+link)),"proxies:\n  - {name: Test, type: vless, server: example.test, port: 443, uuid: "+exampleID+", network: ws, tls: true, ws-opts: {path: /ws, headers: {Host: edge.test}}}"}{
        rows:=parse(s)
        if len(rows)!=1 || rows[0].Name!="Test" || !strings.Contains(rows[0].Profile,"/ws"){t.Fatal("subscription mapping")}
        e,err:=openEngine(rows[0].Profile)
        if err!=nil{t.Fatal(err)}
        e.close()
    }
    if len(parse("vless://broken@example.test:443"))!=0{t.Fatal("invalid ID accepted")}
    if len(parse(strings.Replace(link,"security=tls","security=reality",1)))!=0 {t.Fatal("incomplete REALITY accepted")}
}
// A loopback-only peer verifies the actual VLESS wire request, not just JSON generation.
func TestAuthenticatedTunnel(t *testing.T){
    ln,err:=net.Listen("tcp4","127.0.0.1:0")
    if err!=nil{t.Fatal(err)}
    defer ln.Close()
    e,err:=openEngine(parse("vless://"+exampleID+"@"+ln.Addr().String()+"?type=tcp&security=none#Local")[0].Profile)
    if err!=nil{t.Fatal(err)}
    defer e.close()
    secret:=strings.Repeat("a",32)
    _,err=e.serve(secret)
    if err!=nil{t.Fatal(err)}
    address:=e.listener.Addr().String()
    conn,err:=net.Dial("tcp",address)
    if err!=nil{t.Fatal(err)}
    defer conn.Close()
    conn.SetDeadline(time.Now().Add(7*time.Second))
    reader:=bufio.NewReader(conn)
    fmt.Fprint(conn,"CONNECT example.org:443 HTTP/1.1\r\nHost: example.org:443\r\n\r\n")
    res,err:=http.ReadResponse(reader,nil)
    if err!=nil||res.StatusCode!=407 {t.Fatal("unprotected listener")}
    res.Body.Close()
    conn.Close()
    conn,err=net.Dial("tcp",address)
    if err!=nil{t.Fatal(err)}
    defer conn.Close()
    conn.SetDeadline(time.Now().Add(7*time.Second))
    reader=bufio.NewReader(conn)
    go func(){
        c,err:=ln.Accept();if err!=nil{return};defer c.Close()
        c.SetDeadline(time.Now().Add(6*time.Second))
        b:=make([]byte,18)
        if _,err:=io.ReadFull(c,b);err!=nil||b[0]!=0{return}
        if fmt.Sprintf("%x",b[1:17])!=strings.ReplaceAll(exampleID,"-",""){return}
        io.CopyN(io.Discard,c,int64(b[17]))
        h:=make([]byte,5);if _,err:=io.ReadFull(c,h);err!=nil || h[0]!=1 || h[1]!=1 || h[2]!=187 || h[3]!=2 {return}
        addr:=make([]byte,int(h[4])+4)
        if _,err:=io.ReadFull(c,addr);err!=nil||string(addr)!="example.orgping"{return}
        c.Write([]byte("\x00\x00pong"))
    }()
    fmt.Fprintf(conn,"CONNECT example.org:443 HTTP/1.1\r\nHost: example.org:443\r\nProxy-Authorization: Basic %s\r\n\r\n",base64.StdEncoding.EncodeToString([]byte("viva:"+secret)))
    res,err=http.ReadResponse(reader,&http.Request{Method:"CONNECT"})
    if err!=nil {t.Fatal(err)}; if res.StatusCode!=200 {t.Fatal("CONNECT failed",res.StatusCode)}
    conn.Write([]byte("ping"))
    b:=make([]byte,4)
    if _,err:=io.ReadFull(reader,b);err!=nil||string(b)!="pong"{t.Fatalf("round trip: %v",err)}
}
