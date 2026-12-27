
import QtQuick
import Quickshell
import Quickshell.Io

// Data engine for the Strata Monitor desktop widget.
//
// It finds the running Strata inference server and keeps a fresh snapshot of
// its metrics for the widget to draw. Everything it touches stays on this
// machine:
//
//   - discovery runs the bundled discover.sh, which only looks at two Strata
//     state directories (the desktop app's native-instances folder, and the
//     install folder under ~/.local/share/strata) and prints the newest run
//     config JSON; it reads nothing else and writes nothing;
//   - polling is one request per tick to <server>/metrics, on the server the
//     settings name or the one discovery found, using that server's own API
//     key; no other host is ever contacted.
Item {
    id: root

    // ---- Inputs, set by the widget from the plugin settings --------------

    // Server root, e.g. "http://127.0.0.1:8080". Empty: find it automatically.
    property string serverUrl: ""
    // API key override. Empty: use the key from the discovered run config.
    property string apiKey: ""
    // Poll interval in milliseconds; clamped to [500, 60000] below.
    property int refreshMs: 2000

    // ---- Where the server is ---------------------------------------------

    property string baseUrl: ""         // e.g. "http://127.0.0.1:18500"
    property string activeKey: ""       // key used for polling
    property var discoveredConfig: null // newest run config found, if any
    property string discoveredModel: "" // model name from the run config

    // ---- Connection state --------------------------------------------------
    // One of "pending", "no-server", "offline", "auth", "ok".
    property string status: "pending"
    property string lastError: ""
    property int failStreak: 0
    property real lastSuccessAt: 0
    property real lastDiscoveryAt: 0
    property bool discovering: false
    property bool inFlight: false

    readonly property bool connected: status === "ok"

    // ---- Snapshot from the last successful poll ----------------------------

    property var engine: ({})      // static engine info from /metrics
    property var live: ({})        // live request state
    property var requests: []     // recent finished requests, newest first

    // ---- Derived readings ---------------------------------------------------

    readonly property string model: {
        const fromEngine = typeof engine.model === "string" ? engine.model : "";
        return fromEngine !== "" ? fromEngine : discoveredModel;
    }
    readonly property real maxContext: typeof engine.max_context === "number" ? engine.max_context : 0
    readonly property string engineVersion: typeof engine.version === "string" ? engine.version : ""
    readonly property string kvQuant: typeof engine.kv === "string" ? engine.kv : ""
    readonly property real vramFreeMib: typeof engine.vram_free_mib === "number" ? engine.vram_free_mib : -1

    // Server-side request state: "idle", "reading", "generating", ...
    readonly property string state: {
        if (!connected)
            return status;
        const s = typeof live.state === "string" ? live.state : "";
        return s !== "" ? s : "idle";
    }
    readonly property bool busy: connected && state !== "idle"
    readonly property string phase: typeof live.phase === "string" ? live.phase : ""
    readonly property int queueDepth: typeof live.queued === "number" ? live.queued : 0

    readonly property var lastRequest: requests.length > 0 ? requests[0] : null

    // Tokens of the current (or last) prompt; the context bar reads this.
    readonly property int promptTokens: {
        if (typeof live.prompt_tokens === "number")
            return live.prompt_tokens;
        if (lastRequest !== null && typeof lastRequest.prompt_tokens === "number")
            return lastRequest.prompt_tokens;
        return 0;
    }
    readonly property real contextFill: maxContext > 0
        ? Math.min(1, Math.max(0, promptTokens / maxContext))
        : 0

    // Rolling average decode speed over the recent finished requests.
    readonly property real avgDecodeTokS: {
        let sum = 0;
        let count = 0;
        const window = requests.slice(0, 8);
        for (const request of window) {
            if (typeof request.decode_tok_s === "number" && request.decode_tok_s > 0) {
                sum += request.decode_tok_s;
                count++;
            }
        }
        return count > 0 ? sum / count : 0;
    }

    // The speed to show: the live speed while generating, else the recent
    // average, else the last finished request's speed.
    readonly property real tokPerSec: {
        if (typeof live.tok_s === "number" && live.tok_s > 0)
            return live.tok_s;
        if (avgDecodeTokS > 0)
            return avgDecodeTokS;
        if (lastRequest !== null && typeof lastRequest.decode_tok_s === "number")
            return lastRequest.decode_tok_s;
        return 0;
    }

    // Prefill (prompt reading) speed of the last finished request.
    readonly property real prefillTokPerSec: {
        if (lastRequest === null)
            return 0;
        const read = typeof lastRequest.prompt_read === "number" ? lastRequest.prompt_read : 0;
        const ms = typeof lastRequest.prompt_ms === "number" ? lastRequest.prompt_ms : 0;
        return read > 0 && ms > 0 ? read / (ms / 1000) : 0;
    }

    // Cache hit rate averaged over the recent finished requests.
    readonly property real avgHitRate: {
        let sum = 0;
        let count = 0;
        const window = requests.slice(0, 8);
        for (const request of window) {
            if (typeof request.hit_rate === "number") {
                sum += request.hit_rate;
                count++;
            }
        }
        return count > 0 ? sum / count : -1;
    }

    // Draft acceptance over the same window; -1 when nothing was offered.
    readonly property real draftAcceptRate: {
        let offered = 0;
        let accepted = 0;
        const window = requests.slice(0, 8);
        for (const request of window) {
            if (typeof request.drafts_offered === "number")
                offered += request.drafts_offered;
            if (typeof request.drafts_accepted === "number")
                accepted += request.drafts_accepted;
        }
        return offered > 0 ? accepted / offered : -1;
    }

    // Tokens generated: the running request while busy, else the last one.
    readonly property int generatedTokens: {
        if (typeof live.generated === "number")
            return live.generated;
        if (lastRequest !== null && typeof lastRequest.output_tokens === "number")
            return lastRequest.output_tokens;
        return 0;
    }
    readonly property real elapsedSeconds: {
        if (typeof live.elapsed_s === "number")
            return live.elapsed_s;
        if (lastRequest !== null && typeof lastRequest.duration_s === "number")
            return lastRequest.duration_s;
        return 0;
    }

    // ---- Discovery ----------------------------------------------------------

    Process {
        id: discoverProcess
        stdout: StdioCollector {
            id: discoverOutput
            waitForEnd: true
        }
        onExited: (code, exitStatus) => {
            root.discovering = false;
            root.lastDiscoveryAt = Date.now();
            const text = discoverOutput.text.trim();
            if (text === "" || text.charAt(0) !== "{") {
                // Nothing found in either state directory.
                root.discoveredConfig = null;
                root.discoveredModel = "";
                if (root.baseUrl === "" && root.lastSuccessAt === 0)
                    root.status = "no-server";
                return;
            }
            let config = null;
            try {
                config = JSON.parse(text);
            } catch (error) {
                console.log("strata-monitor: discovery printed something that is not JSON:", "" + error);
                return;
            }
            if (config === null || typeof config !== "object")
                return;
            root.discoveredConfig = config;
            root.discoveredModel = typeof config.model_name === "string" ? config.model_name : "";
            root.applyDiscovered();
        }
    }

    function scriptPath(): string {
        let url = Qt.resolvedUrl("discover.sh").toString();
        if (url.startsWith("file://"))
            url = url.slice("file://".length);
        try {
            url = decodeURIComponent(url);
        } catch (error) {
            // Keep the raw path.
        }
        return url;
    }

    function runDiscovery(): void {
        discoverProcess.command = ["sh", scriptPath()];
        discoverProcess.running = true;
    }

    // Look for a server again, at most every 15 s. Does nothing while the
    // settings name a server: discovery would only confuse things there.
    function rediscover(): void {
        if (root.serverUrl.trim() !== "")
            return;
        if (root.discovering)
            return;
        if (Date.now() - root.lastDiscoveryAt < 15000)
            return;
        root.lastDiscoveryAt = Date.now();
        root.discovering = true;
        root.runDiscovery();
    }

    // ---- Polling -------------------------------------------------------------

    Timer {
        interval: Math.max(500, Math.min(60000, Number(root.refreshMs) || 2000))
        running: true
        repeat: true
        onTriggered: root.poll()
    }

    function poll(): void {
        if (root.inFlight)
            return;
        if (root.baseUrl === "") {
            // No target yet: keep looking for one (rate-limited inside).
            root.rediscover();
            return;
        }
        root.inFlight = true;
        var xhr = new XMLHttpRequest(); // caelestia-audit: allow-network
        xhr.open("GET", root.baseUrl + "/metrics");
        if (root.activeKey !== "")
            xhr.setRequestHeader("Authorization", "Bearer " + root.activeKey);
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== 4) // 4 = done
                return;
            root.inFlight = false;
            root.handleMetrics(xhr.status, xhr.responseText);
            root.maybeRediscover();
        };
        xhr.send();
    }

    function handleMetrics(statusCode: int, body: string): void {
        if (statusCode === 200) {
            let parsed = null;
            try {
                parsed = JSON.parse(body);
            } catch (error) {
                root.lastError = "The server replied with something that is not JSON.";
                root.noteFailure();
                return;
            }
            if (parsed === null || typeof parsed !== "object" || typeof parsed.live !== "object") {
                root.lastError = "The server did not return a metrics object.";
                root.noteFailure();
                return;
            }
            root.engine = typeof parsed.engine === "object" ? parsed.engine : {};
            root.live = parsed.live;
            root.requests = Array.isArray(parsed.requests) ? parsed.requests.slice(0, 12) : [];
            root.lastError = "";
            root.failStreak = 0;
            root.lastSuccessAt = Date.now();
            root.status = "ok";
            return;
        }
        if (statusCode === 401 || statusCode === 403) {
            root.lastError = "The server rejected the API key.";
            root.status = "auth";
            root.failStreak++;
            return;
        }
        root.lastError = "The server replied with status " + statusCode + ".";
        root.noteFailure();
    }

    function noteFailure(): void {
        root.failStreak++;
        if (root.failStreak >= 3)
            root.status = "offline";
    }

    // The server moved or its key changed: look for a fresh run config.
    function maybeRediscover(): void {
        if (root.status === "offline" || root.status === "auth")
            root.rediscover();
    }

    // ---- Target resolution ----------------------------------------------------

    // Turn a discovered run config into a pollable target.
    function applyDiscovered(): void {
        const config = root.discoveredConfig;
        if (config === null)
            return;
        const host = typeof config.host === "string" && config.host !== "" ? config.host : "127.0.0.1";
        const port = typeof config.port === "number" && config.port > 0 ? config.port : 0;
        if (port <= 0) {
            // A run config without a port cannot be polled.
            if (root.lastSuccessAt === 0)
                root.status = "no-server";
            return;
        }
        const key = typeof config.api_key === "string" ? config.api_key : "";
        root.baseUrl = "http://" + host + ":" + String(port);
        root.activeKey = root.apiKey.trim() !== "" ? root.apiKey.trim() : key;
        // A discovered server supersedes a stale failure.
        if (root.lastSuccessAt === 0 || root.status === "offline" || root.status === "no-server")
            root.status = "pending";
        root.poll();
    }

    // Re-read the inputs (a setting changed) and point the poller accordingly.
    function refreshTarget(): void {
        const override = root.serverUrl.trim();
        if (override !== "") {
            let url = override;
            if (!/^https?:\/\//i.test(url))
                url = "http://" + url;
            url = url.replace(/\/+$/, "");
            root.baseUrl = url;
            root.activeKey = root.apiKey.trim();
            root.status = "pending";
            root.poll();
            return;
        }
        if (root.discoveredConfig !== null) {
            root.applyDiscovered();
            return;
        }
        root.rediscover();
    }

    onServerUrlChanged: root.refreshTarget()
    onApiKeyChanged: root.refreshTarget()
    Component.onCompleted: root.refreshTarget()
}
