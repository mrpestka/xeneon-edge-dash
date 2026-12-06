import QtQuick
import QtCore
import QtQuick.Window
import QtWebEngine

// Fullscreen kiosk window for a Corsair Xeneon Edge (2560x720) or any secondary panel.
//
//   qml6 kiosk.qml -- [--output=DP-4] [--theme=tokyo] [--set-theme=NAME|default] [--hold=YYYY-MM-DD] [--picker] [--calmenu] [--shot] [--restart-hours=24]
//
// --theme is the installed default; --set-theme stores a panel choice (what tapping the
// hidden top-left corner does), "default" clears it. The hidden bottom-left corner opens a
// calendar menu whose "Refresh calendars" asks systemd for a fetch (see requestRefresh).
//
// QtWebEngine's V8 (through 6.11.2) never garbage-collects on its own, so the renderer grows
// with every repaint; edge-dash.sh exposes the collector and index.html runs it every 30 s.
// As a safety net the kiosk still exits every --restart-hours (default 24, 0 disables) and
// lets systemd start a fresh process. A dead renderer is reloaded in place.
//
// Picks the screen named by --output; without it, the first 2560x720 screen.
// Re-pins itself if screens change (hotplug / resume). Esc quits, F5 reloads,
// F12 saves screenshot.png next to the page (--shot does the same 4 s after start).
Window {
    id: win
    title: "Edge Dash"
    color: "#faf4ec"
    visible: false
    flags: Qt.Window | Qt.FramelessWindowHint

    readonly property var args: Qt.application.arguments
    function arg(name) {
        for (var i = 0; i < args.length; i++)
            if (args[i].indexOf(name + "=") === 0) return args[i].substring(name.length + 1)
        return ""
    }
    property string targetName: arg("--output")
    property int targetW: 2560
    property int targetH: 720
    property string page: {
        var q = []
        if (arg("--theme")) q.push("theme=" + arg("--theme"))
        if (arg("--hold")) q.push("hold=" + arg("--hold"))
        if (args.indexOf("--picker") >= 0) q.push("picker=1")
        if (args.indexOf("--calmenu") >= 0) q.push("calmenu=1")
        if (arg("--set-theme")) q.push("settheme=" + arg("--set-theme"))
        return Qt.resolvedUrl("index.html") + (q.length ? "?" + q.join("&") : "")
    }

    function findTarget() {
        var scr = Qt.application.screens, byRes = null
        for (var i = 0; i < scr.length; i++) {
            if (targetName && scr[i].name === targetName) return scr[i]
            if (!byRes && scr[i].width === targetW && scr[i].height === targetH) byRes = scr[i]
        }
        return byRes
    }

    function place() {
        var t = findTarget()
        if (!t) {
            console.warn("edge-dash: target screen not found (" + (targetName || targetW + "x" + targetH) + "), retrying in 5s")
            win.visible = false
            retry.restart()
            return
        }
        win.screen = t
        win.x = t.virtualX; win.y = t.virtualY
        win.width = t.width; win.height = t.height
        win.visible = true
        win.visibility = Window.FullScreen
        console.warn("edge-dash: on", t.name, t.width + "x" + t.height)
    }

    Component.onCompleted: place()
    Timer { id: retry; interval: 5000; onTriggered: place() }
    Connections { target: Qt.application; function onScreensChanged() { place() } }

    // A named, on-disk profile: the stock QML default profile is off-the-record, which
    // would forget the theme picked on the panel at every restart.
    WebEngineProfile { id: profile; offTheRecord: false; storageName: "edge-dash" }

    WebEngineView {
        id: view
        anchors.fill: parent
        profile: profile
        url: win.page
        backgroundColor: win.color
        settings.showScrollBars: false
        settings.localContentCanAccessRemoteUrls: true   // lets index.html pull remote iframes/APIs if you add any
        settings.localContentCanAccessFileUrls: true     // index.html reads schedule.json over XHR
        onContextMenuRequested: function(request) { request.accepted = true }
        onJavaScriptConsoleMessage: function(level, message, line, source) {
            if (message === "edge-dash:refresh-calendars") { win.requestRefresh(); return }
            if (message.indexOf("edge-dash:set-zip:") === 0) { win.setZip(message.substring(18)); return }
            console.warn("page:", message, "(" + source.split("/").pop() + ":" + line + ")")
        }
        onLoadingChanged: function(info) {
            if (info.status === WebEngineView.LoadFailedStatus)
                console.warn("edge-dash: load failed", info.errorString)
        }
        onRenderProcessTerminated: function(status, code) {
            console.warn("edge-dash: renderer died (status " + status + ", code " + code + "), reloading")
            recover.restart()
        }
    }
    Timer { id: recover; interval: 1500; onTriggered: view.reload() }

    property real restartHours: arg("--restart-hours") === "" ? 24 : Number(arg("--restart-hours"))
    Timer {
        interval: restartHours * 3600 * 1000; repeat: false; running: restartHours > 0
        onTriggered: { console.warn("edge-dash: scheduled restart"); Qt.exit(75) }
    }

    // The page cannot start processes, so "Refresh calendars" in its bottom-left menu logs a
    // marker that lands here; we touch .refresh-request and edge-schedule.path starts the
    // fetch. Writing files from QML needs QML_XHR_ALLOW_FILE_WRITE=1 (edge-dash.sh sets it).
    function writeFile(url, text, what, then) {
        var x = new XMLHttpRequest()
        x.open("PUT", url)
        x.onreadystatechange = function() {
            if (x.readyState !== XMLHttpRequest.DONE) return
            var ok = x.status === 0 || x.status === 200
            console.warn("edge-dash: " + what + (ok ? "" : " (write failed, status " + x.status + ")"))
            if (ok && then) then()
        }
        x.send(text)
    }
    function requestRefresh() {
        writeFile(Qt.resolvedUrl(".refresh-request"), new Date().toISOString() + "\n", "calendar refresh requested")
    }
    // The weather ZIP lives in ~/.config/edge-dash/weather-zip (outside the repo); the
    // page's keypad sends it here. Only exactly five digits are ever written.
    function setZip(zip) {
        if (!/^[0-9]{5}$/.test(zip)) { console.warn("edge-dash: ignored invalid ZIP"); return }
        var dir = StandardPaths.writableLocation(StandardPaths.GenericConfigLocation)
        writeFile(dir + "/edge-dash/weather-zip", zip + "\n", "weather ZIP set", requestRefresh)
    }

    Shortcut { sequence: "Escape"; onActivated: Qt.quit() }
    Shortcut { sequence: "F5"; onActivated: view.reload() }
    Shortcut { sequence: "F12"; onActivated: win.shoot() }

    function shoot() {
        view.grabToImage(function(result) {
            var p = Qt.resolvedUrl("screenshot.png").toString().replace("file://", "")
            result.saveToFile(p); console.warn("edge-dash: screenshot", p)
        })
    }
    Timer { id: shotTimer; interval: 4000; running: args.indexOf("--shot") >= 0; onTriggered: win.shoot() }
}
