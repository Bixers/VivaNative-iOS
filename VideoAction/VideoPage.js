// Called by Safari only when the user invokes this action on the current page.
var ExtensionPreprocessingJS = {
    run: function (args) {
        const results = [];
        const add = (raw, explicit) => {
            if (!raw || raw.length > 12000 || results.length >= 30) return;
            try {
                const url = new URL(raw, document.baseURI);
                if (url.protocol !== "https:" || url.username || url.password) return;
                if (!explicit && !/\.(mp4|m4v|mov|webm|m3u8|mkv)$/i.test(url.pathname)) return;
                if (!results.includes(url.href)) results.push(url.href);
            } catch (_) {}
        };
        const videos = Array.from(document.querySelectorAll("video"));
        videos.sort((a,b) => Number(a.paused) - Number(b.paused));
        for (const v of videos) {
            if (v.mediaKeys) continue;
            add(v.currentSrc, true);
            add(v.getAttribute("src"), true);
            v.querySelectorAll("source").forEach(s => add(s.getAttribute("src"), true));
        }
        if (!videos.some(v => v.mediaKeys)) {
            document.querySelectorAll("a[href],meta[property='og:video:url'],meta[property='og:video']").forEach(e => add(e.href || e.content, false));
            if (window.performance && performance.getEntriesByType) {
                performance.getEntriesByType("resource").reverse().forEach(e => add(e.name, false));
            }
        }
        args.completionFunction({origin:location.origin, clips:results});
    }
};
