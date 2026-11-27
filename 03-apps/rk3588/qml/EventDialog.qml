import QtQuick 2.15
import QtQuick.Controls 2.15
Dialog {
    id: dialog
    modal: true
    anchors.centerIn: parent
    width: 480
    title: "事件录制"
    property var s: backend.state
    Column {
        width: parent.width
        spacing: 8
        Label { text: "触发前 · "+before.value+" 秒" }
        Slider { id: before; width: parent.width; from: 0; to: 10; stepSize: 0.5; value: 1 }
        Label { text: "触发后 · "+after.value+" 秒" }
        SpinBox { id: after; from: 1; to: 600; value: 5; editable: true }
        CheckBox { id: automatic; text: "按频带主峰幅值触发"; enabled: s.tool === "magnify" && !s.areaMode }
        Row {
            visible: automatic.enabled && automatic.checked; spacing: 12
            SpinBox { id: threshold; from: 1; to: 10000; value: 10; editable: true }
            Label { text: "× 0.01 px"; anchors.verticalCenter: parent.verticalCenter }
        }
        Label { width: parent.width; wrapMode: Text.Wrap; text: "准备后开始缓存原始帧；手动触发或达到阈值时保存前后片段。" }
        Row {
            spacing: 10
            TouchButton { text: "取消"; onClicked: dialog.close() }
            TouchButton { text: "准备触发"; primary: true; onClicked: {
                backend.armEvent(before.value, after.value, automatic.enabled && automatic.checked ? threshold.value/100 : 0)
                if (backend.state.eventArmed) dialog.close()
            } }
        }
        Label { width: parent.width; wrapMode: Text.Wrap; visible: s.error.length > 0; text: s.error; color: "#a52929" }
    }
}
