import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Layouts 1.15
Dialog {
    id: dialog
    anchors.centerIn: parent; width: 760; height: 460
    modal: true; title: "异常文件"
    property var rows: []
    property string deletePath: ""
    property bool busy: backend.state.recoveryBusy
    onOpened: { deletePath=""; rows=backend.inspectDamaged() }
    onBusyChanged: if (visible && !busy) rows=backend.inspectDamaged()
    closePolicy: busy ? Popup.NoAutoClose : Popup.CloseOnEscape
    ColumnLayout {
        anchors.fill: parent; spacing: 8
        Label { Layout.fillWidth: true; wrapMode: Text.Wrap; text: backend.state.recoveryMessage || "恢复将逐帧校验 RAW 并另存连续片段。" }
        Label { visible: dialog.rows.length === 0; text: "没有发现未完成文件或目录结构异常的录像。" }
        ListView {
            Layout.fillWidth: true; Layout.fillHeight: true; model: dialog.rows; clip: true; spacing: 4
            delegate: RowLayout {
                width: ListView.view.width
                Label { Layout.fillWidth: true; wrapMode: Text.WrapAnywhere; text: modelData.name+"\n"+(modelData.bytes/1048576).toFixed(1)+" MiB · "+modelData.reason }
                TouchButton { enabled: modelData.recoverable && !dialog.busy; text: "恢复副本"; onClicked: backend.recoverDamaged(modelData.path) }
                TouchButton { enabled: !dialog.busy; danger: true; text: dialog.deletePath===modelData.path?"确认删除":"删除"; onClicked: {
                    if (dialog.deletePath === modelData.path) {
                        backend.deleteDamaged(modelData.path); dialog.deletePath=""; dialog.rows=backend.inspectDamaged()
                    } else dialog.deletePath=modelData.path
                } }
            }
        }
        Label { visible: backend.state.error.length>0; color: "#a52929"; text: backend.state.error }
        TouchButton { text: dialog.busy?"取消恢复":"关闭"; onClicked: dialog.busy ? backend.cancelRecovery() : dialog.close() }
    }
}
