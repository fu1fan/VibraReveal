#pragma once
#include "measurement.hpp"
#include "analysis_result.hpp"
#include "recording.hpp"
#include "streaming.hpp"
#include <QImage>
#include <QRectF>
#include <QString>
#include <QVariantList>
#include <atomic>

namespace vr::touch {
struct EngineOptions {
    bool demo = false;
    uint32_t width = 1280, height = 800, bits = 10;
    double demoFps = 120;
    std::string device = "/dev/video11", sensor = "/dev/v4l-subdev2", shader, encoder, decoder, storage;
    std::string rknnRuntime = "librknnrt.so";
    StreamOptions stream;
};
struct ViewState {
    QString tool = "preview", message, error, selectionMethod, motionEstimate;
    Format format, replayFormat;
    bool eventArmed = false;
    double preRollSeconds = 0;
    uint64_t spectrumSequence = 0;
    bool ready = false, objectReady = false, edgeReady = false, offlineBusy = false, replayReady = false;
    bool useNpu = false, selectionBusy = false;
    bool regionReady = false, areaMode = false, canChooseEdge = false;
    uint64_t replayIndex = 0;
    double selectionMs = 0;
    bool exposureSupported = false, cameraBusy = false, cameraChangingFps = false, exposureAuto = false;
    double exposureMs = 0, exposureMinMs = 0, exposureMaxMs = 0, exposureEV = 0;
    QString cameraStatus;
    QRect roi;
    double focus = .04, alpha = 20, low = 8, high = 25, processingFps = 60, displacement = 0, peak = 0;
    int selectionStep = 1, samples = 0;
    bool spectrumReady = false, peakValid = false, measurementValid = false, hasReferenceEdge = false;
    double peakAmplitude = 0, quality = 0, inlierFraction = 0, mmPerPixel = 0;
    QPointF referenceEdgePoint, scaleA, scaleB;
    uint64_t sequence = 0, timestamp = 0, displayRevision = 0, referenceSequence = 0;
    QImage image, overlay, inset;
    QVariantList spectrum;
    QString offlineOutput, offlineStage;
    double offlineProgress = 0;
    QVariantList resultWaveform;
    uint64_t windowFirstTimestamp = 0, windowLastTimestamp = 0;
};
class Engine {
  public:
    explicit Engine(EngineOptions);
    ~Engine();
    void start();
    void shutdown();
    ViewState snapshot() const;
    void setTool(const QString &, bool selectFromLiveCamera = false);
    void selectObject(const QRectF &, bool point = false);
    void setSelectionNpu(bool);
    bool hasNpuModels() const;
    void chooseEdge(const QPointF &);
    void chooseReferenceEdge(const QPointF &);
    void clearReferenceEdge();
    void setScale(const QPointF &a, const QPointF &b, double lengthMm);
    void clearScale();
    void confirmObject();
    void confirmRegion();
    void finishSelection();
    void setParameters(double alpha, double low, double high, double fps, double focus);
    void meterExposure(const QPointF &);
    void exposureCompensation(double ev);
    void captureFps(double fps);
    void ensureCameraStable() const;
    void startOffline(const std::string &archive, uint64_t start = 0, double seconds = 0, bool global = false);
    void cancelOffline();
    void replay(const std::string &archive, uint64_t frameIndex, const AnalysisResult &result = {});
    void armEvent(double before, double after, double threshold);
    void disarmEvent();
    void beginRecording();
    Recording recorder;
    Streaming streaming;
    const EngineOptions &options() const { return options_; }

  private:
    struct Command {
        enum Kind { None, Object, Edge, ReferenceEdge, Offline, Replay } kind = None;
        QRectF rect;
        bool point = false;
        std::string path;
        AnalysisResult result;
        uint64_t index = 0, count = 0;
    };
    struct CameraCommand {
        enum Kind { None, Meter, Compensation, Fps } kind = None;
        QPointF point;
        double value = 0;
    } cameraCommand_;
    void requireCameraEdit() const;
    void invalidateMeasurement();
    void resetEdgeSelection();
    void resetScale();
    std::shared_ptr<const EdgeMeasurement> activeEdge_;
    QImage targetOverlay_;
    void resetEvent();
    void startEventRecording(bool triggeredByBand);
    void captureRecording(const std::shared_ptr<const Frame> &frame);
    std::deque<std::shared_ptr<const Frame>> preRoll_;
    size_t preRollLimit_ = 0;
    double triggerThreshold_ = 0, postSeconds_ = 0;
    uint64_t postUntil_ = 0, armSequence_ = 0;
    bool firstPostFrame_ = false;
    EngineOptions options_;
    mutable std::mutex mutex_;
    std::condition_variable cv_;
    ViewState state_;
    Command command_;
    uint64_t generation_ = 0;
    uint64_t motionFrameStep_ = 1;
    uint64_t measurementReadyGeneration_ = UINT64_MAX;
    std::shared_ptr<const Frame> latest_, reference_;
    std::string referenceArchive_;
    double referenceFps_ = 0;
    std::deque<std::shared_ptr<const Frame>> work_;
    std::thread capture_, compute_;
    std::atomic<bool> stopping_{false}, offlineCancel_{false};
    uint64_t admitMotion(bool offline, double fps, double low, double high, double alpha,
                     const std::string &archive = {}, uint64_t start = 0, double seconds = 0);
    void captureLoop();
    void computeLoop();
};
QImage frameImage(const Frame &);
} // namespace vr::touch
