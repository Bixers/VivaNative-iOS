package main

/*
#include <stdlib.h>
*/
import "C"
import (
    "encoding/json"
    "io"
    "log"
    "net/http"
    "time"
    "sync"
)
func main(){}
func quietLogger()*log.Logger{return log.New(io.Discard,"",0)}
var registry=struct{
    sync.Mutex
    engines map[int]*engine
    probes map[*engine]bool
    paused bool
}{engines:make(map[int]*engine),probes:make(map[*engine]bool)}

// Stop retained routes (including players and downloads) as well as probes.
// Keep the registry locked until every listener has closed.
//export VivaSetActive
func VivaSetActive(active C.int) {
    registry.Lock()
    defer registry.Unlock()
    registry.paused = active == 0
    if !registry.paused { return }
    for port, e := range registry.engines {
        delete(registry.engines, port)
        e.close()
    }
    for e := range registry.probes {
        delete(registry.probes, e)
        e.close()
    }
}

//export VivaParse
func VivaParse(raw *C.char) (result *C.char) {
    defer func(){if recover()!=nil {result=nil}}()
    data,err:=json.Marshal(parse(C.GoString(raw)))
    if err!=nil{return nil}
    return C.CString(string(data))
}

//export VivaStart
func VivaStart(raw,secret *C.char)(port C.int){
    defer func(){if recover()!=nil{port=0}}()
    password:=C.GoString(secret)
    if len(password)<32{return 0}
    registry.Lock()
    defer registry.Unlock()
    if registry.paused {return 0}
    e,err:=openEngine(C.GoString(raw))
    if err!=nil{return 0}
    p,err:=e.serve(password)
    if err!=nil{e.close();return 0}
    registry.engines[p]=e
    return C.int(p)
}

//export VivaStop
func VivaStop(port C.int, secret *C.char){
    registry.Lock()
    defer registry.Unlock()
    if e:=registry.engines[int(port)]; e!=nil && e.secret==C.GoString(secret) {
        delete(registry.engines,int(port))
        e.close()
    }
}

//export VivaProbe
func VivaProbe(raw *C.char)(ms C.int){
    defer func(){if recover()!=nil {ms=-1}}()
    e,err:=openEngine(C.GoString(raw))
    if err!=nil{return -1}
    defer e.close()
    registry.Lock()
    if registry.paused { registry.Unlock(); return -1 }
    registry.probes[e]=true
    registry.Unlock()
    defer func(){registry.Lock();delete(registry.probes,e);registry.Unlock()}()
    return C.int(e.probe())
}

//export VivaMediaURL
func VivaMediaURL(port C.int,secret,raw *C.char)*C.char{
    registry.Lock();e:=registry.engines[int(port)];registry.Unlock()
    if e==nil || e.secret!=C.GoString(secret){return nil}
    return C.CString(e.mediaURL(C.GoString(raw)))
}

//export VivaOpenVideo
func VivaOpenVideo(port C.int,key,secret,raw,cookie,ext,referrer *C.char)(address *C.char){
    defer func(){if recover()!=nil{address=nil}}()
    registry.Lock()
    defer registry.Unlock()
    password:=C.GoString(secret)
    if registry.paused || len(password)<32{return nil}
    var tr http.RoundTripper
    if port!=0 {
        parent:=registry.engines[int(port)]
        if parent==nil || parent.core==nil || parent.secret!=C.GoString(key){return nil}
        clone:=parent.client.Transport.(*http.Transport).Clone()
        clone.ResponseHeaderTimeout=45*time.Second
        tr=clone
    }
    e,err:=videoEngine(C.GoString(raw),C.GoString(cookie),C.GoString(ext),tr)
    if err!=nil{return nil}
    e.setOrigin(C.GoString(referrer))
    p,err:=e.serve(password)
    if err!=nil{e.close();return nil}
    registry.engines[p]=e
    return C.CString(e.videoAddress())
}
