import Foundation

/// 生成完全自包含的五线谱 HTML。
///
/// 关键点：iOS 上 `WKWebView.loadHTMLString(_:baseURL:)` **不允许** HTML 字符串加载
/// file:// 的相对路径子资源，`<script src="osmd.min.js">` 会被静默拦截，
/// 结果是谱面空白、`loadMusicXML` 未定义。因此这里把 osmd.min.js 内联进 HTML，
/// 页面不再依赖任何外部文件，用 baseURL = nil 加载也能正常工作。
enum ScoreHtml {

    /// osmd.min.js 只读一次，缓存在内存里（1.1MB，避免每首歌重复 I/O）
    private static var cachedOsmd: String?

    private static func osmdSource() -> String {
        if let c = cachedOsmd { return c }
        guard let url = Bundle.main.url(forResource: "osmd.min", withExtension: "js", subdirectory: "OSMD"),
              var js = try? String(contentsOf: url, encoding: .utf8) else {
            return ""
        }
        // 内联脚本里出现 </script 会提前闭合标签，必须转义
        js = js.replacingOccurrences(of: "</script", with: "<\\/script")
        cachedOsmd = js
        return js
    }

    private static func template() -> String {
        guard let url = Bundle.main.url(forResource: "score", withExtension: "html", subdirectory: "OSMD"),
              let s = try? String(contentsOf: url, encoding: .utf8) else {
            return "<html><body style='background:#fff;color:#000;font:16px -apple-system;padding:20px'>五线谱资源缺失（score.html 未打包）</body></html>"
        }
        return s
    }

    /// 构建可加载的 HTML
    /// - Parameters:
    ///   - xml: MusicXML 文本（空字符串表示只渲染空谱）
    ///   - noteCount: 音符总数，OSMD 渲染完成后通过 iosBridge.onReady 回传
    static func build(xml: String, noteCount: Int) -> String {
        var html = template()

        // 1) JS 侧回调对象名：AndroidBridge -> iosBridge
        html = html.replacingOccurrences(of: "AndroidBridge", with: "iosBridge")

        // 2) 内联 OSMD，消除 file:// 子资源依赖
        let js = osmdSource()
        if !js.isEmpty {
            html = html.replacingOccurrences(
                of: "<script src=\"osmd.min.js\"></script>",
                with: "<script>\n\(js)\n</script>"
            )
        }

        // 3) 注入曲谱并启动渲染（score.html 只导出 loadMusicXML(xmlStr, n)）
        let b64 = Data(xml.utf8).base64EncodedString()
        let boot = """
        <script>
        (function(){
          /* ---- iOS 桥接垫片 ----
             score.html 原本是给 Android 写的，用 `iosBridge.onReady(n)` 这种直接调用
             （Android addJavascriptInterface 风格）。WKWebView 里没有这种对象，
             只有 `window.webkit.messageHandlers.<name>.postMessage(...)`。
             不装这层垫片，页面永远收不到 onReady，练琴时的黄色高亮索引也建不起来。
             统一把回传包成 [类型, ...] 数组，原生侧按类型分发。 */
          window.iosBridge = window.iosBridge || {};
          function _post(a){ try { window.webkit.messageHandlers.iosBridge.postMessage(a); } catch(e){} }
          iosBridge.onReady = function(n){ _post(['ready', n]); };
          iosBridge.onError = function(s){ _post(['err', String(s)]); };
          iosBridge.onMarks = function(){
            var a = Array.prototype.slice.call(arguments);
            a.unshift('marks');
            _post(a);
          };
          iosBridge.onZoom  = function(z){ _post(['zoom', z]); };
          iosBridge.liveLog = function(){
            var a = Array.prototype.slice.call(arguments);
            a.unshift('live');
            _post(a);
          };

          function showBootErr(m){
            try{
              var d=document.createElement('div');
              d.style.cssText='position:fixed;left:8px;top:8px;right:8px;background:#fee;color:#900;font:12px -apple-system;padding:8px;border-radius:6px;z-index:9999;white-space:pre-wrap';
              d.textContent=String(m); document.body.appendChild(d);
            }catch(e){}
          }
          if (typeof loadMusicXML !== 'function'){
            showBootErr('OSMD 未加载（loadMusicXML 未定义）');
            try{ if(window.iosBridge&&iosBridge.onError) iosBridge.onError('osmd missing'); }catch(e){}
            return;
          }
          var b64='\(b64)';
          if(!b64){ showBootErr('曲谱为空'); return; }
          try{
            var bin=atob(b64), bytes=new Uint8Array(bin.length);
            for(var i=0;i<bin.length;i++) bytes[i]=bin.charCodeAt(i);
            var xml=new TextDecoder('utf-8').decode(bytes);
            loadMusicXML(xml, \(noteCount));
          }catch(e){ showBootErr('boot: '+e); }
        })();
        </script>
        """
        if let r = html.range(of: "</body>", options: .backwards) {
            html.insert(contentsOf: boot, at: r.lowerBound)
        } else {
            html += boot
        }
        return html
    }
}
