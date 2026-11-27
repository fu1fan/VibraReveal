#include "analysis_result.hpp"
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <cmath>
#include <cstring>
#include <limits>

namespace vr::touch {
namespace {
constexpr int legacyRowBytes = 20 + 20 + 26 + 26 + 26 + 1 + 5 + 1;
void require(bool ok, const char *error) { if (!ok) throw std::runtime_error(error); }
const QByteArray legacyHeader = "source_sequence,timestamp_ns,displacement_px,displacement_mm,quality,valid\n";
int csvWidth(const QByteArray &header) {
    if (header == traceHeader()) return legacyRowBytes + 27;
    require(header == legacyHeader,"位移 CSV 格式无效");
    return legacyRowBytes;
}
struct VideoHeader {
    uint32_t width, height, bytes, fpsNum, fpsDen;
    uint64_t sequence, timestamp;
};
VideoHeader readHeader(QFile &file) {
    const auto raw = file.read(40);
    require(raw.size() == 40 && raw.startsWith("VRV1"), "放大结果帧头不完整");
    const auto p = reinterpret_cast<const uint8_t *>(raw.constData());
    return {uint32_t(getLE(p+4,4)), uint32_t(getLE(p+8,4)), uint32_t(getLE(p+12,4)),
            uint32_t(getLE(p+32,4)), uint32_t(getLE(p+36,4)), getLE(p+16,8), getLE(p+24,8)};
}
} // namespace

AnalysisResult readAnalysisInfo(const QString &path, ArchiveReader &source) {
    AnalysisResult r;
    r.path = path;
    const int suffix = path.lastIndexOf(".vri.");
    require(suffix >= 0 && path.endsWith(".vrv"), "无法确定结果对应的 RAW 录像");
    r.source = path.left(suffix + 4);
    QFile video(path);
    require(!QFileInfo(path).isSymLink() && !QFileInfo(r.source).isSymLink() && video.open(QIODevice::ReadOnly), "结果或源文件不可用");
    const auto h = readHeader(video);
    require(h.width && h.width <= source.width && h.height && h.height <= source.height &&
            h.bytes == uint64_t(h.width)*h.height*4 && h.fpsNum == source.fpsNum && h.fpsDen == source.fpsDen,
            "结果尺寸或采样率与源录像不符");
    const uint64_t unit = 40ULL + h.bytes;
    require(video.size() > 0 && uint64_t(video.size()) % unit == 0, "结果含不完整帧");
    r.count = uint64_t(video.size()) / unit;
    const auto frames = source.frameCount();
    r.width = h.width;
    r.height = h.height;
    r.fps = source.fps();
    QFile metadata(path + ".json");
    if (!metadata.exists()) {
        Frame first;
        source.readAt(0, first);
        require(h.sequence >= first.sequence, "历史结果起点位于原片之外");
        r.first = h.sequence - first.sequence;
        require(r.first < frames && r.count <= frames-r.first, "历史结果超出原片范围");
        r.legacy = true;
        return r;
    }
    require(!QFileInfo(metadata).isSymLink() && metadata.size() <= 1024*1024 && metadata.open(QIODevice::ReadOnly),
            "结果参数文件无法读取");
    const auto obj = QJsonDocument::fromJson(metadata.readAll()).object();
    bool indexOk = false;
    r.first = obj["firstFrame"].toString().toULongLong(&indexOk);
    require(indexOk && r.first < frames && r.count <= frames-r.first, "结果超出原片范围");
    const auto roi = obj["roi"].toArray();
    require(obj["version"].toInt() == 1 && obj["source"].toString() == QFileInfo(r.source).fileName() &&
            obj["firstFrame"].toString() == QString::number(r.first) && obj["frames"].toString() == QString::number(r.count) &&
            roi.size() == 4, "结果参数与原片不符");
    r.roi = QRect(roi[0].toInt(-1),roi[1].toInt(-1),roi[2].toInt(),roi[3].toInt());
    require(r.roi.width() == int(h.width) && r.roi.height() == int(h.height) &&
            QRect(0,0,int(source.width),int(source.height)).contains(r.roi), "结果 ROI 无效");
    r.low = obj["lowHz"].toDouble();
    r.high = obj["highHz"].toDouble();
    r.alpha = obj["phaseGain"].toDouble();
    r.scale = obj["mmPerPixel"].toDouble();
    if (obj["edgeMeasurement"].toBool()) {
        const auto summary = obj["traceOverview"].toArray();
        require(summary.size() <= 512, "位移概览超出范围");
        r.overview = summary.toVariantList();
        r.trace = path + ".csv";
        QFile csv(r.trace);
        require(!QFileInfo(r.trace).isSymLink() && QFileInfo(r.trace).isFile() && csv.open(QIODevice::ReadOnly),
                "位移 CSV 缺失");
        const auto header = csv.readLine(160);
        require(uint64_t(csv.size()) == uint64_t(header.size()) + r.count*csvWidth(header),
                "位移 CSV 缺失或长度不符");
    }
    return r;
}

QImage readAmplifiedFrame(const AnalysisResult &r, uint64_t index, const Frame &source) {
    require(index < r.count, "结果帧索引无效");
    const uint64_t pixels = uint64_t(r.width)*r.height;
    QFile file(r.path);
    require(file.open(QIODevice::ReadOnly) && file.seek(index*(40+4*pixels)), "无法定位放大结果帧");
    const auto h = readHeader(file);
    require(h.width == r.width && h.height == r.height && h.bytes == 4*pixels &&
            h.sequence == source.sequence && h.timestamp == source.timestamp && h.fpsDen &&
            double(h.fpsNum)/h.fpsDen == r.fps, "放大帧与 RAW 身份不匹配");
    QImage out(int(r.width),int(r.height),QImage::Format_Grayscale8);
    require(!out.isNull(), "放大结果超出可用内存");
    for (uint32_t y=0; y<r.height; ++y) {
        const auto row = file.read(qint64(r.width)*4);
        require(row.size() == qint64(r.width)*4, "放大结果帧截断");
        auto *dest = out.scanLine(int(y));
        const auto *p = reinterpret_cast<const uint8_t *>(row.constData());
        for (uint32_t x=0; x<r.width; ++x) {
            const uint32_t word = getLE(p+4*x,4);
            float pixel;
            std::memcpy(&pixel,&word,sizeof(pixel));
            require(std::isfinite(pixel), "放大结果含无效像素");
            dest[x] = uint8_t(std::clamp(pixel,0.f,1.f)*255.f);
        }
    }
    return out;
}

TraceOverview::TraceOverview(uint64_t frames)
    : frames_(frames), buckets_(size_t(std::min<uint64_t>(frames,512))) {}
void TraceOverview::append(uint64_t index, const EdgeSample &sample) {
    if (index >= frames_) throw std::runtime_error("位移概览样本超出分析区间");
    auto &bucket = buckets_[size_t(index*buckets_.size()/frames_)];
    ++bucket.count;
    if (!sample.valid) return;
    if (!bucket.valid || sample.displacement < bucket.min) {
        bucket.min = sample.displacement; bucket.minAt = index;
    }
    if (!bucket.valid || sample.displacement > bucket.max) {
        bucket.max = sample.displacement; bucket.maxAt = index;
    }
    ++bucket.valid;
}
QJsonArray TraceOverview::json() const {
    QJsonArray out;
    for (const auto &b : buckets_) {
        out.append(QJsonObject{{"samples",double(b.count)}, {"valid",double(b.valid)},
                               {"min",b.min}, {"max",b.max}, {"minIndex",double(b.minAt)},
                               {"maxIndex",double(b.maxAt)}});
    }
    return out;
}

QByteArray traceHeader() { return "source_sequence,timestamp_ns,displacement_px,displacement_mm,quality,valid,inlier_fraction\n"; }
QByteArray traceRow(uint64_t seq, uint64_t ts, double pixels, double quality, bool valid, double scale, double inlierFraction) {
    auto field=[](double value, bool present) {
        return (present && std::isfinite(value) ? QByteArray::number(value,'e',16) : QByteArray()).rightJustified(26,' ');
    };
    return QByteArray::number(qulonglong(seq)).rightJustified(20,' ') + ',' +
           QByteArray::number(qulonglong(ts)).rightJustified(20,' ') + ',' +
           field(pixels,valid) + ',' + field(pixels*scale,valid && scale > 0) + ',' +
           field(quality,true) + ',' + (valid ? "1," : "0,") + field(inlierFraction,true) + '\n';
}
TraceWindow readTraceWindow(const AnalysisResult &r, uint64_t index, const Frame &current) {
    TraceWindow w;
    if (r.trace.isEmpty()) return w;
    QFile file(r.trace);
    require(file.open(QIODevice::ReadOnly), "无法读取位移 CSV");
    const auto header = file.readLine(160);
    const int rowBytes = csvWidth(header);
    const uint64_t begin = index > 255 ? index-255 : 0;
    require(file.seek(header.size() + begin*rowBytes), "无法定位位移窗口");
    Spectrum fft(r.fps);
    for (auto i=begin; i<=index; ++i) {
        const auto row = file.read(rowBytes);
        const auto fields = row.trimmed().split(',');
        require(row.size() == rowBytes && fields.size() == (header == legacyHeader ? 6 : 7), "位移 CSV 行损坏");
        bool seqOk = false, tsOk = false, dispOk = false, qualOk = false;
        const auto seq = fields[0].toULongLong(&seqOk), ts = fields[1].toULongLong(&tsOk);
        require(seqOk && tsOk && seq == current.sequence-(index-i) && (i != index || ts == current.timestamp),
                "位移序号或时间戳与 RAW 不符");
        const auto value = fields[2].toDouble(&dispOk), quality = fields[4].toDouble(&qualOk);
        const bool valid = fields[5].trimmed() == "1";
        require(qualOk && std::isfinite(quality) && (valid ? dispOk && std::isfinite(value) : fields[5].trimmed() == "0"),
                "位移样本无效");
        if (valid) fft.append(value,ts); else fft.reset(r.fps);
        w.waveform.append(valid ? QVariant(value) : QVariant());
        if (i == begin) w.firstTimestamp = ts;
        w.lastTimestamp = ts;
        w.displacement = value; w.quality = quality; w.valid = valid;
        if (fields.size() == 7) {
            bool ok = false;
            w.inlierFraction = fields[6].toDouble(&ok);
            require(ok && w.inlierFraction >= 0 && w.inlierFraction <= 1, "位移 CSV 内点比例无效");
        }
    }
    w.spectrum = fft.result(r.low,r.high);
    return w;
}
void writeJson(AtomicFile &file, const QJsonObject &data) {
    const auto bytes = QJsonDocument(data).toJson();
    file.write(bytes.constData(),size_t(bytes.size()));
}
} // namespace vr::touch
