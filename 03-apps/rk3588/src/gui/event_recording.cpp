#include "engine.hpp"
#include <QDateTime>
#include <QDir>
#include <QUuid>
#include <algorithm>
#include <cmath>

namespace vr::touch {
void Engine::resetEvent() {
    preRoll_.clear();
    preRollLimit_ = 0;
    state_.eventArmed = false;
    state_.preRollSeconds = 0;
}

void Engine::armEvent(double before, double after, double threshold) {
    std::lock_guard<std::mutex> lock(mutex_);
    const auto phase = recorder.status().state;
    if (stopping_ || !state_.ready || (state_.tool != "magnify" && state_.tool != "preview") ||
        state_.eventArmed || streaming.status().busy || state_.cameraBusy ||
        phase == RecordingStatus::Recording || phase == RecordingStatus::Draining)
        throw std::runtime_error("请先结束当前任务，并等待相机稳定");
    if (!std::isfinite(before) || before < 0 || before > 10 ||
        !std::isfinite(after) || after < .1 || after > 600 ||
        !std::isfinite(threshold) || threshold < 0)
        throw std::runtime_error("预录、触发后时长或阈值无效");
    if (threshold > 0 && (state_.tool != "magnify" || !state_.edgeReady || state_.areaMode))
        throw std::runtime_error("请在实时测量中选择边缘后设置幅值触发");
    const auto count = size_t(std::ceil(before * state_.format.fps()));
    const auto memory = availableMemory();
    const auto reserve = RecordingOptions{}.memoryReserve;
    const auto frameBytes = state_.format.frameBytes() + sizeof(Frame) + 128;
    if (memory <= reserve || (count + 8) * frameBytes > std::min<uint64_t>(1ULL << 30, (memory - reserve) / 2))
        throw std::runtime_error("预录所需内存过多，请缩短预录时间");
    resetEvent();
    preRollLimit_ = count;
    postSeconds_ = after;
    postUntil_ = 0;
    triggerThreshold_ = threshold;
    armSequence_ = latest_ ? latest_->sequence : 0;
    state_.eventArmed = true;
}

void Engine::disarmEvent() {
    std::lock_guard<std::mutex> lock(mutex_);
    resetEvent();
}

void Engine::startEventRecording(bool triggeredByBand) {
    const bool armed = state_.eventArmed;
    const auto name = QDateTime::currentDateTime().toString("yyyyMMdd-HHmmss-zzz") + "-" +
                      QUuid::createUuid().toString(QUuid::Id128).left(8) + ".vri";
    const auto path = QDir(QString::fromStdString(options_.storage)).filePath(name);
    auto prefix = std::move(preRoll_);
    resetEvent();
    RecordingOptions options;
    if (armed) options.triggerCause = triggeredByBand ? "band-amplitude" : "manual";
    recorder.start(path.toStdString(), state_.format, std::move(options), std::move(prefix));
    firstPostFrame_ = armed;
    postUntil_ = 0;
}

void Engine::beginRecording() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (stopping_ || !state_.ready || state_.cameraBusy ||
        (state_.tool != "preview" && state_.tool != "magnify"))
        throw std::runtime_error("请等待采集画面就绪");
    startEventRecording(false);
}

void Engine::captureRecording(const std::shared_ptr<const Frame> &frame) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (stopping_) return;
    if (state_.eventArmed) {
        if ((triggerThreshold_ > 0 && state_.tool != "magnify") ||
            (frame->sequence % 32 == 0 && availableMemory() < RecordingOptions{}.memoryReserve + state_.format.frameBytes()*8)) {
            resetEvent();
            state_.error = "预录已解除，测量已停止或可用内存不足";
        } else if (triggerThreshold_ > 0 && state_.spectrumSequence > armSequence_ &&
                   state_.peakValid && state_.spectrumReady && state_.measurementValid &&
                   state_.peakAmplitude >= triggerThreshold_) {
            try {
                startEventRecording(true);
            } catch (const std::exception &e) {
                state_.error = QString::fromUtf8(e.what());
            }
        } else {
            if (preRollLimit_) {
                if (preRoll_.size() == preRollLimit_) preRoll_.pop_front();
                preRoll_.push_back(frame);
                state_.preRollSeconds = double(preRoll_.size()) / state_.format.fps();
            }
            return;
        }
    }
    if (!recorder.submit(frame)) return;
    if (firstPostFrame_) {
        postUntil_ = frame->timestamp + uint64_t(postSeconds_ * 1e9);
        firstPostFrame_ = false;
    }
    if (postUntil_ && frame->timestamp + uint64_t(std::llround(1e9/state_.format.fps())) >= postUntil_) {
        recorder.stop("触发后录制区间完成");
        postUntil_ = 0;
    }
}
} // namespace vr::touch
