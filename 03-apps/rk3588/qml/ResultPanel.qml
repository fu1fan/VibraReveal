import QtQuick 2.15
import QtQuick.Controls 2.15
import VibraReveal 1.0

Panel {
    id: panel
    property var sessionData
    property var backendController
    title: "放大结果 · 同步回放"
    subtitle: sessionData.fileName
    Text {
        width: parent.width
        text: sessionData.resultLegacy ? "历史 VRV · 未记录选区与参数" :
              sessionData.resultRoi.width+" × "+sessionData.resultRoi.height+" px · "+sessionData.resultLow+"–"+sessionData.resultHigh+" Hz · 增益 "+sessionData.resultAlpha
        wrapMode: Text.Wrap
    }
    Text { text: "原片帧 "+sessionData.resultFrame+" · 放大区域"; font.bold: true }
    FrameView { width: parent.width; height: 120; channel: 1; controller: panel.backendController }
    Text {
        visible: overview.columns.length > 0
        text: "全片位移 · 点选峰值定位，橙色标记无效样本"
        font.bold: true; width: parent.width; wrapMode: Text.Wrap
    }
    Canvas {
        id: overview
        objectName: "resultOverview"
        property var columns: panel.backendController ? panel.backendController.resultOverview : []
        property real cursorFrame: panel.sessionData.resultFrame - panel.sessionData.resultFirst
        visible: columns.length > 0; width: parent.width; height: visible ? 70 : 0
        onColumnsChanged: requestPaint()
        onCursorFrameChanged: requestPaint()
        onPaint: {
            var ctx=getContext("2d"), n=columns.length, scale=1e-8
            ctx.clearRect(0,0,width,height)
            for (var i=0;i<n;i++) scale=Math.max(scale,Math.abs(columns[i].min),Math.abs(columns[i].max))
            ctx.fillStyle="#d2dbe4"; ctx.fillRect(0,height/2,width,1)
            for (var j=0;j<n;j++) {
                var b=columns[j], x=j*width/n, w=Math.max(1,width/n)
                if (b.valid < b.samples) { ctx.fillStyle="#bd6216"; ctx.fillRect(x,height-6,w,6) }
                if (!b.valid) continue
                var top=height/2-b.max/scale*(height/2-8), bottom=height/2-b.min/scale*(height/2-8)
                ctx.fillStyle="#075ac5"; ctx.fillRect(x,top,w,Math.max(1,bottom-top))
            }
            ctx.fillStyle="#161a20"; ctx.fillRect(Math.min(width-1,width*cursorFrame/Math.max(1,panel.sessionData.resultCount-1)),0,1,height)
        }
        MouseArea {
            anchors.fill: parent
            onClicked: {
                var n=overview.columns.length
                if (!n) return
                var i=Math.min(n-1,Math.max(0,Math.floor(mouse.x*n/width)))
                var b=overview.columns[i]
                var frame=b.valid ? (Math.abs(b.min)>Math.abs(b.max) ? b.minIndex : b.maxIndex) : Math.ceil(i*panel.sessionData.resultCount/n)
                panel.backendController.seek(frame/panel.sessionData.fps)
            }
        }
    }
    Text {
        visible: sessionData.resultTrace
        text: "最近 256 帧位移 · "+(sessionData.resultScale>0 ? "mm" : "px")
        font.bold: true
    }
    Canvas {
        id: wave
        visible: sessionData.resultTrace
        width: parent.width; height: visible ? 68 : 0
        property var samples: panel.sessionData.resultWaveform
        onSamplesChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0,0,width,height)
            var points = samples || [], maxValue = 0
            for (var i=0; i<points.length; i++) {
                if (typeof points[i] === "number") maxValue = Math.max(maxValue,Math.abs(points[i]))
            }
            ctx.strokeStyle="#b1bdca"
            ctx.beginPath(); ctx.moveTo(0,height/2); ctx.lineTo(width,height/2); ctx.stroke()
            ctx.strokeStyle="#075ac5"; ctx.lineWidth=2; ctx.beginPath()
            var move = true
            for (var j=0; j<points.length; j++) {
                if (typeof points[j] !== "number") { move=true; continue }
                var x=j*width/Math.max(1,points.length-1)
                var y=height/2-points[j]*(height/2-12)/Math.max(maxValue,1e-8)
                if (move) ctx.moveTo(x,y); else ctx.lineTo(x,y)
                move=false
            }
            ctx.stroke()
            ctx.fillStyle="#414e60"; ctx.font="12px sans-serif"
            ctx.fillText("±"+(maxValue*(panel.sessionData.resultScale || 1)).toPrecision(3),2,11)
        }
    }
    Text {
        width: parent.width; visible: sessionData.resultTrace; wrapMode: Text.Wrap
        text: sessionData.spectrumReady ? (sessionData.peakValid ? "窗内主峰 "+Number(sessionData.peak).toFixed(2)+" Hz" : "窗内无显著主峰") :
              "连续有效样本 "+sessionData.samples+" / 256"
    }
    Text {
        visible: sessionData.resultTrace
        text: (sessionData.measurementValid ? "有效" : "无效")+" · 拟合质量 "+Number(sessionData.quality).toFixed(2)+" · 内点 "+(100*sessionData.inlierFraction).toFixed(0)+"%"
    }
    FrameView { visible: sessionData.resultTrace; width: parent.width; height: visible ? 100 : 0; channel: 2; controller: panel.backendController }
    TouchButton {
        objectName: "exportSpectrumWindow"; visible: sessionData.resultTrace; width: parent.width
        enabled: sessionData.spectrumReady && !sessionData.playing && sessionData.replayReady
        text: "导出当前窗频谱 · CSV + JSON"
        onClicked: panel.backendController.exportSpectrumWindow()
    }
    Text { visible: sessionData.spectrumExport.length > 0; width: parent.width; wrapMode: Text.WrapAnywhere; text: "已导出 "+sessionData.spectrumExport }
    Text {
        visible: sessionData.resultTrace; width: parent.width; wrapMode: Text.Wrap
        text: "全时段位移 CSV · "+sessionData.resultName+".csv"
    }
}
