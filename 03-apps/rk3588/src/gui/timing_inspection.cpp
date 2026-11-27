#include "controller.hpp"
#include "backend_io.hpp"
#include <chrono>
#include <cmath>

namespace vr::touch {
void Controller::inspectTiming() {
    handle([&] {
        if (timingTask_.valid() || tool_!="replay" || playing_ || currentFile_.isEmpty() ||
            view_.offlineBusy || recordingBusy() || engine_.streaming.status().busy)
            throw std::runtime_error("请暂停回放并结束当前任务后再检查时间戳");
        timingPath_=currentFile_; timingStart_=analysisStart_; timingSeconds_=analysisSeconds_;
        const auto first=analysisStart_;
        const uint64_t count=analysisSeconds_>0 ?
            std::max<uint64_t>(1,uint64_t(std::ceil(analysisSeconds_*fileFps_-1e-9))) : UINT64_MAX;
        cancelTiming_=false;
        timingTask_=std::async(std::launch::async,[this,path=timingPath_,first,count] {
            ArchiveReader archive(path.toStdString());
            const auto r=archive.inspectTiming(first,count,[this]{return cancelTiming_.load();});
            QString message=QString("区间 %1 帧 · 有效间隔 %2/%3（%4%） · 有效间隔平均 %5 Hz · 最大间隔偏差 %6%")
                .arg(r.frames).arg(r.validIntervals).arg(r.frames-1)
                .arg(r.validPercent,0,'f',1).arg(r.effectiveFps,0,'f',2).arg(r.maxJitterPercent,0,'f',2);
            if(r.firstAnomalyIndex!=UINT64_MAX)
                message+=QString("\n首个异常在原片帧 %1（源序号 %2）。")
                    .arg(r.firstAnomalyIndex).arg(r.firstAnomalySequence);
            if(r.firstBreakIndex!=UINT64_MAX)
                message+=QString("\n断点在原片帧 %1。最长连续段为 %2–%3 帧。")
                    .arg(r.firstBreakIndex).arg(r.longest.start).arg(r.longest.start+r.longest.count-1);
            else if(r.maxJitterPercent>1) message+="\n分析时会对连续抖动重采样。";
            else if(r.frames>1) message+="\n该区间采样连续。";
            return QVariantMap{{"message",message}, {"frames",double(r.frames)},
                               {"validPercent",r.validPercent},{"maxJitter",r.maxJitterPercent},
                               {"canApply",r.firstBreakIndex!=UINT64_MAX && r.longest.count>=3},
                               {"first",double(r.longest.start)},{"count",double(r.longest.count)}};
        });
        timing_={{"busy",true},{"message","正在检查帧头和时间戳…"}};
    });
}
void Controller::cancelTiming() { cancelTiming_=true; }
void Controller::pollTiming() {
    if(timingPath_.isEmpty()) return;
    const bool current=tool_=="replay" && currentFile_==timingPath_ &&
                       analysisStart_==timingStart_ && analysisSeconds_==timingSeconds_;
    if(!current) { cancelTiming_=true; timing_.clear(); }
    if(timingTask_.valid()) {
        if(timingTask_.wait_for(std::chrono::seconds(0))!=std::future_status::ready) return;
        try {
            auto result=timingTask_.get();
            if(current) timing_=result;
        } catch(const std::exception& e) {
            if(current) timing_={{"message",QString::fromUtf8(e.what())}};
        }
    }
    if(!current) timingPath_.clear();
}
void Controller::useContinuousRange() {
    handle([&] {
        if(tool_!="replay" || playing_ || view_.offlineBusy || !timing_.value("canApply").toBool() ||
           currentFile_!=timingPath_ || analysisStart_!=timingStart_ || analysisSeconds_!=timingSeconds_)
            throw std::runtime_error("请先检查当前暂停区间的时间戳");
        const auto first=timing_["first"].toULongLong();
        const auto count=timing_["count"].toULongLong();
        analysisStart_=first;
        analysisSeconds_=double(count)/fileFps_;
        position_=double(first)/fileFps_;
        engine_.replay(currentFile_.toStdString(),first);
    });
}
} // namespace vr::touch
