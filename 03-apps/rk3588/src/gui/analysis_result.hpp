#pragma once

#include "backend_io.hpp"
#include "measurement.hpp"
#include <QFile>
#include <QImage>
#include <QJsonObject>
#include <QJsonArray>
#include <QRect>
#include <QVariantList>

namespace vr::touch {

// VRV1 remains readable without a manifest. New analyses record metadata in an
// adjacent JSON file and one fixed-width CSV row per source sample for cheap seeks.
struct AnalysisResult {
    QString path, source, trace;
    QRect roi;
    uint64_t first = 0, count = 0;
    uint32_t width = 0, height = 0;
    double fps = 0, low = 0, high = 0, alpha = 0, scale = 0;
    bool legacy = false;
    QVariantList overview;
};

AnalysisResult readAnalysisInfo(const QString &path, ArchiveReader &source);
QImage readAmplifiedFrame(const AnalysisResult &, uint64_t index, const Frame &source);
// The complete trace collapses to at most one column per touch-screen pixel.
class TraceOverview {
  public:
    explicit TraceOverview(uint64_t frames);
    void append(uint64_t index, const EdgeSample &);
    QJsonArray json() const;
  private:
    struct Bucket { uint64_t count=0, valid=0, minAt=0, maxAt=0; double min=0, max=0; };
    uint64_t frames_;
    std::vector<Bucket> buckets_;
};
QByteArray traceHeader();
QByteArray traceRow(uint64_t sequence, uint64_t timestamp, double pixels, double quality,
                    bool valid, double mmPerPixel, double inlierFraction = 1);

struct TraceWindow {
    QVariantList waveform;
    SpectrumResult spectrum;
    double displacement = 0, quality = 0, inlierFraction = 0;
    bool valid = false;
    uint64_t firstTimestamp = 0, lastTimestamp = 0;
};
TraceWindow readTraceWindow(const AnalysisResult &, uint64_t index, const Frame &current);
void writeJson(AtomicFile &, const QJsonObject &);
} // namespace vr::touch
