package main

import (
    "encoding/base64"
    "encoding/json"
    "net/url"
    "regexp"
    "strconv"
    "strings"

    "gopkg.in/yaml.v3"
)

// Only copy supported fields. A subscription cannot provide routing rules,
// local listeners, file paths, log settings or arbitrary core configuration.
type node struct {
    Name, Server, ID, Network, Security, Flow, SNI, Fingerprint string
    PublicKey, ShortID, Spider, Path, Host, Service, Mode, ALPN string
    Port int
}
type object = map[string]any
var idPattern = regexp.MustCompile("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
var sidPattern = regexp.MustCompile("^(?:[a-fA-F0-9]{2}){0,8}$")
func (n *node) valid() bool {
    if n.Port < 1 || n.Port > 65535 || !idPattern.MatchString(n.ID) || n.Server == "" { return false }
    for _, v := range []string{n.Server,n.Host,n.SNI,n.Path,n.Service,n.Fingerprint,n.Name} {
        if len(v)>4096 || strings.ContainsAny(v,"\r\n\x00") {return false}
    }
    if strings.ContainsAny(n.Server," /\\@?#") {return false}
    switch n.Network {
    case "", "raw": n.Network="tcp"
    case "tcp","ws","grpc","httpupgrade","xhttp":
    default: return false
    }
    if n.Security=="" {n.Security="none"}
    switch n.Security {
    case "none","tls":
    case "reality":
        b,err:=base64.RawURLEncoding.DecodeString(strings.TrimRight(n.PublicKey,"="))
        if err!=nil || len(b)!=32 || n.SNI=="" || !sidPattern.MatchString(n.ShortID) {return false}
        n.PublicKey=strings.TrimRight(n.PublicKey,"=")
        if n.Fingerprint=="" {n.Fingerprint="chrome"}
    default: return false
    }
    if n.Flow!="" && (n.Flow!="xtls-rprx-vision" || n.Network!="tcp" || n.Security=="none"){return false}
    if n.Name=="" {n.Name="VLESS · "+strings.ToUpper(n.Network)}
    if len([]rune(n.Name))>100 {n.Name=string([]rune(n.Name)[:100])}
    return true
}

func fromURI(raw string) (node,bool) {
    u,e:=url.Parse(raw)
    if e!=nil || u.Scheme!="vless" || u.User==nil {return node{},false}
    q:=u.Query()
    port,_:=strconv.Atoi(u.Port())
    if enc:=q.Get("encryption"); enc!="" && enc!="none" {return node{},false}
    if h:=q.Get("headerType"); h!="" && h!="none" {return node{},false}
    if q.Get("extra")!="" || q.Get("allowInsecure")=="1" || q.Get("allowInsecure")=="true" {return node{},false}
    n:=node{Name:u.Fragment,Server:u.Hostname(),Port:port,ID:u.User.Username(),Network:q.Get("type"),Security:q.Get("security"),Flow:q.Get("flow"),SNI:q.Get("sni"),Fingerprint:q.Get("fp"),PublicKey:q.Get("pbk"),ShortID:q.Get("sid"),Spider:q.Get("spx"),Host:q.Get("host"),Path:q.Get("path"),Service:q.Get("serviceName"),Mode:q.Get("mode"),ALPN:q.Get("alpn")}
    ok:=n.valid()
    return n,ok
}
func str(m object,key string) string {v,_:=m[key].(string);return v}
func fromClash(m object) (node,bool) {
    if str(m,"type")!="vless" || m["skip-cert-verify"]==true {return node{},false}
    port,_:=m["port"].(int)
    if port==0 {port,_=strconv.Atoi(str(m,"port"))}
    n:=node{Name:str(m,"name"),Server:str(m,"server"),ID:str(m,"uuid"),Port:port,Network:str(m,"network"),Flow:str(m,"flow"),SNI:str(m,"servername"),Fingerprint:str(m,"client-fingerprint")}
    if n.SNI=="" {n.SNI=str(m,"sni")}
    if m["tls"]==true {n.Security="tls"}
    if r,ok:=m["reality-opts"].(object);ok {
        n.Security="reality"; n.PublicKey=str(r,"public-key"); n.ShortID=str(r,"short-id")
        if _,exists:=r["short-id"];exists {if _,ok:=r["short-id"].(string);!ok{return node{},false}}
    }
    if opts,ok:=m["ws-opts"].(object);ok {
        n.Path=str(opts,"path")
        if headers,ok:=opts["headers"].(object);ok {n.Host=str(headers,"Host");if n.Host=="" {n.Host=str(headers,"host")}}
    }
    if g,ok:=m["grpc-opts"].(object);ok {n.Service=str(g,"grpc-service-name")}
    if list,ok:=m["alpn"].([]any);ok {var values []string;for _,v:=range list {if a,ok:=v.(string);ok {values=append(values,a)}};n.ALPN=strings.Join(values,",")}
    ok:=n.valid()
    return n,ok
}
type summary struct { Name, Detail, Profile string }
func parse(raw string) []summary {
    if len(raw)>4<<20 {return nil}
    raw=strings.TrimSpace(strings.TrimPrefix(raw,"\ufeff"))
    compact:=strings.Join(strings.Fields(raw),"")
    for _,enc:=range []*base64.Encoding{base64.StdEncoding,base64.RawStdEncoding,base64.URLEncoding,base64.RawURLEncoding} {
        if b,e:=enc.DecodeString(compact);e==nil && strings.Contains(string(b),"vless") {raw=string(b);break}
    }
    rows:=[]summary{}
    seen:=map[string]bool{}
    add:=func(n node,ok bool){
        if !ok || len(rows)>=512 {return}
        b,_:=json.Marshal(n)
        key:=string(b)
        if seen[key] {return};seen[key]=true
        rows=append(rows,summary{n.Name,strings.ToUpper(n.Network+" · "+n.Security),key})
    }
    for _,line:=range strings.Split(raw,"\n") {
        line=strings.TrimSpace(line)
        if strings.HasPrefix(line,"vless://") {add(fromURI(line))}
    }
    if len(rows)==0 && strings.Contains(raw,"proxies") {
        var doc struct{Proxies []object}
        if yaml.Unmarshal([]byte(raw),&doc)==nil {for _,m:=range doc.Proxies {add(fromClash(m))}}
    }
    return rows
}
func (n node) config() []byte {
    stream:=object{"network":n.Network,"security":n.Security}
    if n.Security=="tls" {
        tls:=object{"serverName":n.SNI,"fingerprint":n.Fingerprint}
        if n.ALPN!="" {tls["alpn"]=strings.Split(n.ALPN,",")}
        stream["tlsSettings"]=tls
    } else if n.Security=="reality" {
        stream["realitySettings"]=object{"serverName":n.SNI,"fingerprint":n.Fingerprint,"publicKey":n.PublicKey,"shortId":n.ShortID,"spiderX":n.Spider}
    }
    switch n.Network {
    case "ws":stream["wsSettings"]=object{"path":n.Path,"host":n.Host}
    case "grpc":stream["grpcSettings"]=object{"serviceName":n.Service,"multiMode":n.Mode=="multi"}
    case "httpupgrade":stream["httpupgradeSettings"]=object{"path":n.Path,"host":n.Host}
    case "xhttp":stream["xhttpSettings"]=object{"path":n.Path,"host":n.Host,"mode":n.Mode}
    }
    settings:=object{"address":n.Server,"port":n.Port,"id":n.ID,"encryption":"none","flow":n.Flow}
    b,_:=json.Marshal(object{"log":object{"loglevel":"none"},"outbounds":[]object{{"protocol":"vless","settings":settings,"streamSettings":stream}}})
    return b
}
