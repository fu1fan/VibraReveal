#pragma once
#include "engine.hpp"
#include <QElapsedTimer>
#include <QObject>
#include <QTimer>
#include <future>
namespace vr::touch {
class Controller : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantMap state READ state NOTIFY changed)
    Q_PROPERTY(QVariantList files READ files NOTIFY filesChanged)
    Q_PROPERTY(QVariantList results READ results NOTIFY filesChanged)
    Q_PROPERTY(QVariantList resultOverview READ resultOverview NOTIFY resultChanged)
    Q_PROPERTY(QVariantMap timing READ timing NOTIFY changed)
  public:
    explicit Controller(EngineOptions, QObject *parent = nullptr);
    ~Controller() override;
    QVariantMap state() const { return state_; }
    QVariantList resultOverview() const { return result_.overview; }
    QVariantList results() const { return results_; }
    QVariantList files() const { return files_; }
    QVariantMap timing() const { return timing_; }
    QImage image(int channel) const;
    QImage overlay() const { return view_.overlay; }
    QVariantList spectrum() const { return view_.spectrum; }
    Q_INVOKABLE void tool(const QString &);
    Q_INVOKABLE void view(bool native);
    Q_INVOKABLE void mode(const QString &);
    Q_INVOKABLE void selectObject(qreal x, qreal y, qreal w, qreal h, bool point);
    Q_INVOKABLE void selectionNpu(bool enabled);
    Q_INVOKABLE void selectEdge(qreal x, qreal y);
    Q_INVOKABLE void confirmObject();
    Q_INVOKABLE void confirmEdge();
    Q_INVOKABLE void magnifyRegion();
    Q_INVOKABLE void analysisRange(double seconds, bool fromCurrent = false);
    Q_INVOKABLE void inspectTiming();
    Q_INVOKABLE void cancelTiming();
    Q_INVOKABLE void useContinuousRange();
    Q_INVOKABLE void analyzeGlobal();
    Q_INVOKABLE void parameters(double alpha, double low, double high, double fps, double sensitivity);
    Q_INVOKABLE void meterExposure(qreal x,qreal y);
    Q_INVOKABLE void exposureCompensation(double ev);
    Q_INVOKABLE void captureFps(double fps);
    Q_INVOKABLE void record();
    Q_INVOKABLE void armEvent(double before, double after, double threshold);
    Q_INVOKABLE void disarmEvent();
    Q_INVOKABLE void referenceEdge(qreal x, qreal y);
    Q_INVOKABLE void clearReferenceEdge();
    Q_INVOKABLE void scale(qreal x1, qreal y1, qreal x2, qreal y2, double millimeters);
    Q_INVOKABLE void clearScale();
    Q_INVOKABLE QVariantList inspectDamaged() const;
    Q_INVOKABLE void recoverDamaged(const QString &path);
    Q_INVOKABLE void deleteDamaged(const QString &path);
    Q_INVOKABLE void cancelRecovery();
    Q_INVOKABLE void stopRecording();
    Q_INVOKABLE void refreshFiles();
    Q_INVOKABLE void openFile(int index);
    Q_INVOKABLE void openResult(const QString &path);
    Q_INVOKABLE void exportSpectrumWindow();
    Q_INVOKABLE void stepFrame(int delta);
    Q_INVOKABLE void deleteFile(const QString &path);
    Q_INVOKABLE void seek(double seconds);
    Q_INVOKABLE void playPause();
    Q_INVOKABLE void analyze();
    Q_INVOKABLE void cancelAnalysis();
    Q_INVOKABLE void transferFile(int index);
    Q_INVOKABLE void retryStream();
    Q_INVOKABLE void stopStream();
    Q_INVOKABLE void clearError();
    Q_INVOKABLE bool canClose();
    Engine &engine() { return engine_; }
  signals:
    void changed();
    void filesChanged();
    void resultChanged();
    void frameChanged();

  private:
    Engine engine_;
    std::atomic<bool> cancelTiming_{false};
    std::future<QVariantMap> timingTask_;
    QVariantMap timing_;
    QString timingPath_;
    uint64_t timingStart_=0;
    double timingSeconds_=0;
    void pollTiming();
    std::atomic<bool> cancelRecovery_{false};
    std::future<QString> recovery_;
    QString recoveryMessage_;
    QElapsedTimer storageClock_;
    uint64_t freeDisk_ = 0;
    bool diskKnown_ = false;
    void checkRecovery();
    QString damagedFile(const QString &path) const;
    QTimer timer_;
    ViewState view_;
    QVariantMap state_;
    QVariantList files_, results_;
    AnalysisResult result_;
    QString spectrumExport_;
    QString tool_ = "preview", mode_ = "local", error_, pendingMode_, selectionReturn_ = "preview";
    bool native_ = false, previousNative_ = false, playing_ = false;
    uint64_t displayRevision_ = UINT64_MAX, lastWritten_ = 0;
    QString lastSaved_;
    QString fileMessage_;
    QString currentFile_;
    uint64_t analysisStart_ = 0;
    double analysisSeconds_ = 0;
    double fileFps_ = 0, fileDuration_ = 0, position_ = 0, playOrigin_ = 0;
    QElapsedTimer playback_, writeClock_, previewClock_;
    int previewFrames_ = 0;
    double previewFps_ = 0;
    double writeRate_ = 0;
    void poll();
    void loadResult(const QString &path);
    void handle(const std::function<void()> &);
    bool recordingBusy() const;
};
} // namespace vr::touch
