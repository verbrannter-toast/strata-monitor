pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import QtCore
import Caelestia.Config
import qs.components
import qs.services
import "."

// Desktop widget: a ring card that watches the local Strata inference
// server. The ring is the model's context usage - a round bar that fills
// like a battery does - and the glyph inside it says what the model is
// doing right now: waiting, reading the prompt, or writing tokens. Beside
// it sit the model name, the current speed and the numbers behind the ring.
//
// - Drag the card to move it; the position is remembered.
//   Double-click the card to put it back to its default corner.
// - The server is found automatically from Strata's own state folders, or
//   named in the plugin settings ("Server URL" / "API key"). Only that
//   server is ever contacted; nothing else on the network is touched.
Item {
    id: root

    // Filled in by Background.qml for the properties declared here.
    property ShellScreen screen: null

    // The desktop layer only passes input to this region when the Plasma
    // wallpaper is shown instead of Caelestia's.
    property var inputRegion: Region {
        item: root.visible ? card : null
    }

    // The shell's Material palette, under the names this widget uses.
    readonly property color themeSurface: Colours.palette.m3surfaceContainer
    readonly property color themeTrack: Colours.palette.m3surfaceContainerHighest
    readonly property color themeSubtle: Colours.palette.m3onSurfaceVariant
    readonly property color themeAccent: Colours.palette.m3primary
    readonly property color themeSecondary: Colours.palette.m3secondary
    readonly property color themeWarn: Colours.palette.m3error

    // ---- Tweak these ----------------------------------------------------
    readonly property bool alignRight: true
    readonly property bool alignBottom: false
    readonly property int edgeMargin: 32        // distance from the left/right edge
    readonly property int verticalMargin: 72    // distance from top/bottom (clears the bar)
    readonly property int padding: 12           // same space on all four sides of the card
    readonly property int cardWidth: 300        // fixed width; the height follows the content
    readonly property int ringSize: 76          // diameter of the context ring
    readonly property int ringThickness: 7      // stroke width of the ring
    readonly property int ringGap: 14           // space between the ring and the text column
    readonly property bool onlyFirstScreen: true // show on one monitor only
    readonly property real fullBarAt: 0.85      // context fraction above which the ring warns
    readonly property color healthyColour: "#22c55e"
    readonly property color awayColour: "#f59e0b"
    // ---------------------------------------------------------------------

    // Glyphs are fonts, so they are sized in points (96 dpi: 1 px = 0.75 pt).
    // The font box carries padding the ink does not, so half the ring is a
    // little smaller than the artwork's 0.6 box - the controller-battery rule.
    readonly property font glyphFont: Tokens.font.icon.size(Math.round(ringSize * 0.5 * 0.75)).build()

    StrataSource {
        id: source

        serverUrl: store.serverUrl
        apiKey: store.apiKey
        refreshMs: store.refreshMs
    }

    Settings {
        id: store

        // The first five are the plugin's settings: the shell's Plugins page
        // writes them here, so they are read fresh.
        property string serverUrl: ""
        property string apiKey: ""
        property int refreshMs: 2000
        property bool showDetails: true
        property bool showWhenOffline: true

        // Widget position: -1,-1 means "never moved".
        property point cardPos: Qt.point(-1, -1)

        category: "Plugin_strata-monitor"

        onCardPosChanged: root.place()
    }

    readonly property bool onThisScreen: {
        if (!onlyFirstScreen || !screen)
            return true;
        return screen.name === Quickshell.screens[0]?.name;
    }

    // ---- Position (draggable, remembered) -------------------------------

    readonly property real maxX: Math.max(0, root.width - card.width)
    readonly property real maxY: Math.max(0, root.height - card.height)

    function clampX(v: real): real {
        return Math.max(0, Math.min(root.maxX, v));
    }

    function clampY(v: real): real {
        return Math.max(0, Math.min(root.maxY, v));
    }

    function place(): void {
        if (dragHandler.active)
            return;
        const dx = alignRight ? root.maxX - edgeMargin : edgeMargin;
        const dy = alignBottom ? root.maxY - verticalMargin : verticalMargin;
        card.x = clampX(store.cardPos.x >= 0 ? store.cardPos.x : dx);
        card.y = clampY(store.cardPos.y >= 0 ? store.cardPos.y : dy);
    }

    function resetPosition(): void {
        store.cardPos = Qt.point(-1, -1);
    }

    onWidthChanged: place()
    onHeightChanged: place()
    Component.onCompleted: Qt.callLater(place)

    // Shown while there is something to say: a live reading, a connecting
    // note, or - when the setting allows it - the explanation for a server
    // that is stopped or unreachable.
    visible: onThisScreen && (source.connected || source.status === "pending" || store.showWhenOffline)

    // ---- Formatting ------------------------------------------------------

    function fmtCount(n: real): string {
        if (n >= 1000000)
            return (n / 1000000).toFixed(2) + "M";
        if (n >= 1000)
            return (n / 1000).toFixed(1) + "K";
        return String(Math.round(n));
    }

    function fmtRate(n: real): string {
        if (n >= 1000)
            return (n / 1000).toFixed(1) + "K";
        return n.toFixed(1);
    }

    function fmtPercent(x: real): string {
        return (x * 100).toFixed(1) + "%";
    }

    // ---- Status ----------------------------------------------------------

    // The glyph inside the ring: what the model is doing right now, or why
    // it is not. Reading pulls the prompt in, writing pushes tokens out.
    readonly property string stateGlyph: {
        if (!source.connected) {
            if (source.status === "pending")
                return "sync";
            return "error";
        }
        switch (source.state) {
        case "idle":
            return "hourglass_empty";
        case "reading":
            return "download";
        case "generating":
            return "edit";
        default:
            return "auto_awesome";
        }
    }

    // One tone for the ring and its glyph: the accent while the model works,
    // green while it waits, amber when the context runs full - or when the
    // server has gone quiet.
    readonly property bool ringWarn: !source.connected && source.status !== "pending"
        || (source.connected && source.contextFill > root.fullBarAt)
    readonly property color ringColour: {
        if (!source.connected)
            return source.status === "pending" ? root.themeSubtle : root.awayColour;
        return root.ringWarn ? root.themeWarn : root.themeAccent;
    }
    readonly property color glyphColour: {
        if (!source.connected)
            return source.status === "pending" ? root.themeSubtle : root.awayColour;
        return source.busy ? root.themeAccent : root.healthyColour;
    }

    readonly property string statusText: {
        if (source.connected) {
            if (source.busy)
                return source.phase !== "" ? source.state + " · " + source.phase : source.state;
            return "idle";
        }
        switch (source.status) {
        case "no-server":
            return "No Strata server found";
        case "auth":
            return "Server rejected the API key";
        case "offline":
            return "Server unreachable";
        default:
            return "Connecting…";
        }
    }

    readonly property string hint: {
        if (source.connected)
            return "";
        if (source.status === "auth")
            return "Check the API key in the plugin settings.";
        if (source.status === "no-server")
            return "Start Strata, or name a server in the plugin settings.";
        return source.lastError !== "" ? source.lastError : "Is Strata running?";
    }

    // The context fraction, eased so the ring glides between readings.
    property real shownFill: source.contextFill
    Behavior on shownFill {
        NumberAnimation {
            duration: 400
            easing.type: Easing.OutCubic
        }
    }

    // ---- The card ----------------------------------------------------------

    Rectangle {
        id: card

        width: root.cardWidth
        height: content.implicitHeight + root.padding * 2
        radius: 18
        color: Qt.alpha(root.themeSurface, 0.92)

        onWidthChanged: root.place()
        onHeightChanged: root.place()

        HoverHandler {
            cursorShape: Qt.OpenHandCursor
        }

        DragHandler {
            id: dragHandler

            target: card
            xAxis.minimum: 0
            xAxis.maximum: root.maxX
            yAxis.minimum: 0
            yAxis.maximum: root.maxY
            cursorShape: Qt.ClosedHandCursor

            onActiveChanged: {
                if (!active)
                    store.cardPos = Qt.point(card.x, card.y);
            }
        }

        TapHandler {
            acceptedButtons: Qt.LeftButton
            onDoubleTapped: root.resetPosition()
        }

        Column {
            id: content

            x: root.padding
            y: root.padding
            width: root.cardWidth - root.padding * 2
            spacing: 10

            // The ring, and the column of facts beside it.
            RowLayout {
                width: parent.width
                spacing: root.ringGap

                Item {
                    id: ringArea

                    Layout.preferredWidth: root.ringSize
                    Layout.preferredHeight: root.ringSize
                    Layout.alignment: Qt.AlignVCenter

                    Shape {
                        id: ring

                        width: root.ringSize
                        height: root.ringSize
                        anchors.horizontalCenter: parent.horizontalCenter
                        preferredRendererType: Shape.CurveRenderer

                        ShapePath {
                            strokeColor: root.themeTrack
                            strokeWidth: root.ringThickness
                            fillColor: "transparent"

                            PathAngleArc {
                                centerX: ring.width / 2
                                centerY: ring.height / 2
                                radiusX: (ring.width - root.ringThickness) / 2
                                radiusY: (ring.height - root.ringThickness) / 2
                                startAngle: -90
                                sweepAngle: 360
                            }
                        }

                        ShapePath {
                            strokeColor: root.ringColour
                            strokeWidth: root.ringThickness
                            fillColor: "transparent"
                            capStyle: ShapePath.RoundCap

                            PathAngleArc {
                                centerX: ring.width / 2
                                centerY: ring.height / 2
                                radiusX: (ring.width - root.ringThickness) / 2
                                radiusY: (ring.height - root.ringThickness) / 2
                                startAngle: -90
                                // shownFill is already eased above, so the arc glides.
                                sweepAngle: Math.max(0.5, Math.min(359.9, 360 * root.shownFill))
                            }
                        }
                    }

                    // What the model is doing, drawn in the middle of the ring.
                    MaterialIcon {
                        anchors.centerIn: ring
                        text: root.stateGlyph
                        color: root.glyphColour
                        fill: 1
                        fontStyle: root.glyphFont
                    }
                }

                ColumnLayout {
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 3

                    Text {
                        Layout.fillWidth: true
                        text: source.model !== "" ? source.model : "Strata"
                        color: root.themeSecondary
                        font.pixelSize: 14
                        font.bold: true
                        elide: Text.ElideRight
                    }

                    Text {
                        text: source.connected && source.tokPerSec > 0
                            ? root.fmtRate(source.tokPerSec) + " tok/s"
                            : "—"
                        color: root.themeAccent
                        font.pixelSize: 16
                        font.bold: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.statusText
                        color: root.themeSubtle
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: source.connected
                        text: source.maxContext > 0
                            ? root.fmtPercent(source.contextFill) + " · " + root.fmtCount(source.promptTokens) + " / " + root.fmtCount(source.maxContext)
                            : "context unknown"
                        color: root.themeSubtle
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }
                }
            }

            // Detail row (optional): cache and draft statistics.
            Text {
                id: detailRow

                width: parent.width
                visible: source.connected && store.showDetails
                    && (source.avgHitRate >= 0 || source.draftAcceptRate >= 0 || source.prefillTokPerSec > 0)
                text: {
                    const parts = [];
                    if (source.avgHitRate >= 0)
                        parts.push("hit " + root.fmtPercent(source.avgHitRate));
                    if (source.draftAcceptRate >= 0)
                        parts.push("drafts " + root.fmtPercent(source.draftAcceptRate));
                    if (source.prefillTokPerSec > 0)
                        parts.push("prefill " + root.fmtRate(source.prefillTokPerSec) + "/s");
                    return parts.join(" · ");
                }
                color: root.themeSubtle
                font.pixelSize: 11
                elide: Text.ElideRight
            }

            // The explanation shown while the server is not answering.
            Text {
                id: hintRow

                width: parent.width
                visible: !source.connected && source.status !== "pending"
                text: root.hint
                color: root.awayColour
                font.pixelSize: 11
                wrapMode: Text.Wrap
            }
        }
    }
}
