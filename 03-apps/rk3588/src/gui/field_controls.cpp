#include "controller.hpp"
#include "backend_io.hpp"
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <QUuid>

namespace vr::touch {
void Controller::armEvent(double before, double after, double threshold) {
    handle([&] {
        if (mode_ != "local" || (tool_ != "record" && tool_ != "magnify"))
            throw std::runtime_error("请在本机录制或实时放大页准备触发");
        engine_.armEvent(before, after, threshold);
    });
}
void Controller::disarmEvent() { engine_.disarmEvent(); poll(); }
void Controller::referenceEdge(qreal x, qreal y) {
    handle([&] { engine_.chooseReferenceEdge(QPointF(x,y)); });
}
void Controller::clearReferenceEdge() { handle([&] { engine_.clearReferenceEdge(); }); }
void Controller::scale(qreal x1, qreal y1, qreal x2, qreal y2, double mm) {
    handle([&] { engine_.setScale({x1,y1}, {x2,y2}, mm); });
}
void Controller::clearScale() { handle([&] { engine_.clearScale(); }); }

QVariantList Controller::inspectDamaged() const {
    QVariantList rows;
    const QDir storage(QString::fromStdString(engine_.options().storage));
    for (const auto &f : storage.entryInfoList({"*.vri", "*.vri.partial", "*.vrv.partial"},
                                                QDir::Files | QDir::NoSymLinks, QDir::Time)) {
        QString reason;
        if (f.suffix() == "partial") {
            reason = "写入未完成";
        } else {
            try {
                ArchiveReader(f.absoluteFilePath().toStdString()).frameCount();
                continue;
            } catch (const std::exception &e) { reason = QString::fromUtf8(e.what()); }
        }
        rows.append(QVariantMap{{"name", f.fileName()}, {"path", f.absoluteFilePath()},
                                {"bytes", f.size()}, {"reason", reason},
                                {"recoverable", !f.fileName().endsWith(".vrv.partial")}});
    }
    return rows;
}
QString Controller::damagedFile(const QString &path) const {
    if (mode_ != "local" || tool_ != "files" || recordingBusy() || recovery_.valid() ||
        engine_.streaming.status().busy || view_.offlineBusy)
        throw std::runtime_error("请等待当前读写操作结束");
    for (const auto &row : inspectDamaged())
        if (row.toMap()["path"].toString() == path) return path;
    throw std::runtime_error("文件状态已改变，请刷新列表");
}
void Controller::recoverDamaged(const QString &path) {
    handle([&] {
        const auto source = damagedFile(path);
        if (source.endsWith(".vrv.partial"))
            throw std::runtime_error("请从源 RAW 重新生成放大结果");
        const QFileInfo f(source);
        const auto name = f.completeBaseName() + "-recovered-" +
                          QUuid::createUuid().toString(QUuid::Id128).left(8) + ".vri";
        const auto destination = f.dir().absoluteFilePath(name);
        cancelRecovery_ = false;
        recoveryMessage_ = "正在逐帧校验连续片段…";
        recovery_ = std::async(std::launch::async, [this,source,destination] {
            const auto frames = recoverRecording(source.toStdString(), destination.toStdString(),
                                                 [this] { return cancelRecovery_.load(); });
            QSaveFile metadata(destination + ".json");
            const QJsonObject data{{"version",1},{"frames",double(frames)},{"recovered",true},
                                   {"recoveredFrom",QFileInfo(source).fileName()},
                                   {"stopReason","异常中断后恢复的连续片段"}};
            const auto json = QJsonDocument(data).toJson();
            const bool described = metadata.open(QIODevice::WriteOnly) &&
                                   metadata.write(json) == json.size() && metadata.commit();
            return QString("已另存 %1 帧至 %2%3").arg(frames).arg(QFileInfo(destination).fileName(),
                         described ? QString{} : QString("（附属说明写入失败）"));
        });
    });
}
void Controller::deleteDamaged(const QString &path) {
    handle([&] {
        const auto target = damagedFile(path);
        if (!QFile::remove(target)) throw std::runtime_error("无法删除异常文件");
        recoveryMessage_ = "已删除 " + QFileInfo(target).fileName();
    });
}
void Controller::checkRecovery() {
    if (!recovery_.valid() || recovery_.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
    try { recoveryMessage_ = recovery_.get(); }
    catch (const std::exception &e) { recoveryMessage_ = QString::fromUtf8(e.what()); }
    refreshFiles();
}
void Controller::cancelRecovery() { cancelRecovery_ = true; }
} // namespace vr::touch
