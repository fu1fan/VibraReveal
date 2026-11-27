#include "measurement.hpp"
#include <algorithm>
#include <cmath>
#include <complex>
#include <limits>
#include <stdexcept>
namespace vr::touch {
constexpr double pi = 3.14159265358979323846;
double pixel(const Frame &f, uint32_t x, uint32_t y) {
    if (x >= f.width || y >= f.height || f.stride < uint64_t(f.width) * (f.bits == 8 ? 1 : 2) ||
        f.data.size() != uint64_t(f.stride) * f.height || !f.bits || f.bits > 16)
        throw std::runtime_error("测量帧格式无效");
    const auto p = f.data.data() + size_t(y) * f.stride + x * (f.bits == 8 ? 1 : 2);
    return double((f.bits == 8 ? p[0] : uint32_t(p[0]) | (uint32_t(p[1]) << 8)) & ((1u << f.bits) - 1)) /
           ((1u << f.bits) - 1);
}
void EdgeSignal::setReference(const Frame &f, const std::vector<uint8_t> &edges, double x, double y,
                              unsigned radius) {
    points_.clear();
    fit_.clear();
    width_ = f.width;
    height_ = f.height;
    bits_ = f.bits;
    if (edges.size() != size_t(width_) * height_ || width_ < 3 || height_ < 3 || !std::isfinite(x) ||
        !std::isfinite(y))
        throw std::runtime_error("请先获取有效对象边缘");
    uint32_t bx = 0, by = 0;
    double nearest = std::numeric_limits<double>::infinity();
    for (uint32_t j = 1; j + 1 < height_; ++j)
        for (uint32_t i = 1; i + 1 < width_; ++i)
            if (edges[size_t(j) * width_ + i]) {
                const double d = (i - x) * (i - x) + (j - y) * (j - y);
                if (d < nearest) {
                    nearest = d;
                    bx = i;
                    by = j;
                }
            }
    if (!std::isfinite(nearest) || nearest > 96 * 96)
        throw std::runtime_error("触点附近没有可测量边缘，请重新选择");
    nx_ = (pixel(f, bx + 1, by) - pixel(f, bx - 1, by)) * .5;
    ny_ = (pixel(f, bx, by + 1) - pixel(f, bx, by - 1)) * .5;
    const double norm = std::hypot(nx_, ny_);
    if (norm < 1e-4)
        throw std::runtime_error("所选边缘梯度过弱");
    nx_ /= norm;
    ny_ /= norm;
    for (uint32_t j = std::max(1, int(by) - int(radius)); j < std::min(height_ - 1, by + radius + 1); ++j)
        for (uint32_t i = std::max(1, int(bx) - int(radius)); i < std::min(width_ - 1, bx + radius + 1);
             ++i) {
            if (!edges[size_t(j) * width_ + i])
                continue;
            double gx = (pixel(f, i + 1, j) - pixel(f, i - 1, j)) * .5,
                   gy = (pixel(f, i, j + 1) - pixel(f, i, j - 1)) * .5;
            if (gx * nx_ + gy * ny_ > .7 * std::hypot(gx, gy) && std::hypot(gx, gy) > 1e-4)
                points_.push_back({i, j, pixel(f, i, j), gx, gy});
        }
    if (points_.size() < 4) {
        points_.clear();
        throw std::runtime_error("有效边缘像素不足，请选择更长的清晰边缘");
    }
    bx_ = bx;
    by_ = by;
    // Flanks provide different intensities and gradients so uniform lighting
    // changes and small translations can be estimated independently.
    for (const auto &p : points_) {
        for (int step : {-4, 0, 4}) {
            const int sx = int(p.x) + int(std::lround(step * nx_));
            const int sy = int(p.y) + int(std::lround(step * ny_));
            if (sx < 1 || sy < 1 || sx >= int(width_) - 1 || sy >= int(height_) - 1)
                continue;
            const double g = .5 * (nx_ * (pixel(f, sx + 1, sy) - pixel(f, sx - 1, sy)) +
                                   ny_ * (pixel(f, sx, sy + 1) - pixel(f, sx, sy - 1)));
            fit_.push_back({uint32_t(sx), uint32_t(sy), pixel(f, sx, sy), g});
        }
    }
    meanReference_ = meanGradient_ = referenceEnergy_ = gradientEnergy_ = crossEnergy_ = 0;
    for (const auto &p : fit_) {
        meanReference_ += p.reference;
        meanGradient_ += p.gradient;
    }
    meanReference_ /= fit_.size();
    meanGradient_ /= fit_.size();
    for (const auto &p : fit_) {
        const double r = p.reference - meanReference_, g = p.gradient - meanGradient_;
        referenceEnergy_ += r * r;
        gradientEnergy_ += g * g;
        crossEnergy_ += r * g;
    }
    if (referenceEnergy_ < 1e-9 || gradientEnergy_ < 1e-9 ||
        referenceEnergy_ * gradientEnergy_ - crossEnergy_ * crossEnergy_ <
            .001 * referenceEnergy_ * gradientEnergy_) {
        points_.clear();
        throw std::runtime_error("边缘层次不足，无法分离亮度变化与位移");
    }
}
EdgeSample EdgeSignal::evaluate(const Frame &f) const {
    if (!valid() || f.width != width_ || f.height != height_ || f.bits != bits_)
        throw std::runtime_error("测量参考与当前帧不匹配");
    double sum = 0, sum2 = 0, referenceResponse = 0, gradientResponse = 0;
    for (const auto &p : fit_) {
        const double y = pixel(f, p.x, p.y);
        sum += y;
        sum2 += y * y;
        referenceResponse += (p.reference - meanReference_) * y;
        gradientResponse += (p.gradient - meanGradient_) * y;
    }
    // Solve centered least squares: current = gain * reference +
    // motion * normalGradient + offset, with motion = -gain * displacement.
    const double det = referenceEnergy_ * gradientEnergy_ - crossEnergy_ * crossEnergy_;
    const double gain = (gradientEnergy_ * referenceResponse - crossEnergy_ * gradientResponse) / det;
    const double motion = (referenceEnergy_ * gradientResponse - crossEnergy_ * referenceResponse) / det;
    const double variance = std::max(0., sum2 - sum * sum / fit_.size());
    const double residual = std::max(0., variance - gain * referenceResponse - motion * gradientResponse);
    const double error = std::sqrt(residual / std::max(variance, 1e-12));
    EdgeSample sample;
    if (gain <= .25 || gain >= 4.)
        return sample;
    sample.displacement = -motion / gain;
    sample.quality = std::clamp(1. - error, 0., 1.);
    const double offset = sum / fit_.size() - gain * meanReference_ - motion * meanGradient_;
    // Count local residuals in intensity units. Allow three sensor codes for
    // quantization and a fraction of the local contrast for model error.
    const double tolerance =
        std::max(3. / double((1u << f.bits) - 1), .25 * std::sqrt(variance / fit_.size()));
    size_t inliers = 0;
    for (const auto &p : fit_) {
        const double predicted = gain * p.reference + motion * p.gradient + offset;
        if (std::abs(predicted - pixel(f, p.x, p.y)) <= tolerance)
            ++inliers;
    }
    sample.inlierFraction = double(inliers) / fit_.size();
    sample.valid = error <= .25 && sample.inlierFraction >= .75 && std::abs(sample.displacement) <= 1.5;
    return sample;
}
void EdgeMeasurement::setReference(const Frame &f, const std::vector<uint8_t> &edges, double x, double y) {
    background_.reset();
    target_.setReference(f, edges, x, y);
}
void EdgeMeasurement::setBackground(const Frame &f, const std::vector<uint8_t> &edges, double x, double y) {
    if (!valid())
        throw std::runtime_error("请先选择目标边缘");
    EdgeSignal candidate;
    candidate.setReference(f, edges, x, y);
    if (std::abs(target_.alignment(candidate)) < .985)
        throw std::runtime_error("请选择与目标边缘平行的固定参照边缘");
    const auto &targetPoints = target_.points();
    const auto &referencePoints = candidate.points();
    size_t t = 0, r = 0;
    // Samples are in raster order; reject a shared physical edge sample even
    // when the user taps two different positions along the same broad patch.
    while (t < targetPoints.size() && r < referencePoints.size()) {
        const auto ti = uint64_t(targetPoints[t].y) * f.width + targetPoints[t].x;
        const auto ri = uint64_t(referencePoints[r].y) * f.width + referencePoints[r].x;
        if (ti == ri)
            throw std::runtime_error("参照边缘与目标重叠，请选择独立固定边缘");
        if (ti < ri)
            ++t;
        else
            ++r;
    }
    background_ = std::move(candidate);
}
EdgeSample EdgeMeasurement::evaluate(const Frame &f) const {
    auto target = target_.evaluate(f);
    if (background_) {
        const auto background = background_->evaluate(f);
        target.displacement -= std::copysign(1., target_.alignment(*background_)) * background.displacement;
        target.quality = std::min(target.quality, background.quality);
        target.inlierFraction = std::min(target.inlierFraction, background.inlierFraction);
        target.valid = target.valid && background.valid;
    }
    return target;
}
Spectrum::Spectrum(double fps, size_t n) : fps_(fps), size_(n) {
    if (n < 16 || n > 65536 || (n & (n - 1)))
        throw std::runtime_error("FFT 长度必须为 16–65536 内的二次幂");
    reset(fps);
}
void Spectrum::reset(double fps) {
    if (!std::isfinite(fps) || fps <= 0)
        throw std::runtime_error("频谱采样率无效");
    fps_ = fps;
    last_ = 0;
    values_.clear();
    timestamps_.clear();
}
void Spectrum::append(double v, uint64_t timestamp) {
    if (!std::isfinite(v))
        throw std::runtime_error("非有限测量样本");
    if (!values_.empty() &&
        (timestamp <= last_ || std::abs(double(timestamp - last_) * fps_ / 1e9 - 1) > .2)) {
        values_.clear();
        timestamps_.clear();
        last_ = 0;
        throw std::runtime_error("测量采样不连续，频谱已清空");
    }
    last_ = timestamp;
    values_.push_back(v);
    timestamps_.push_back(timestamp);
    if (values_.size() > size_) {
        values_.pop_front();
        timestamps_.pop_front();
    }
}
SpectrumResult Spectrum::result(double low, double high) const {
    SpectrumResult r;
    r.samples = values_.size();
    if (values_.size() < size_)
        return r;
    std::vector<std::complex<double>> a(size_);
    // Window endpoints preserve the measured time span. Interpolate the
    // scalar displacement onto this grid for a uniform-interval FFT.
    const auto origin = timestamps_.front();
    const double span = double(timestamps_.back() - origin);
    double mean = 0, sum = 0;
    size_t right = 1;
    for (size_t i = 0; i < size_; ++i) {
        const double t = span * i / (size_ - 1);
        while (right + 1 < size_ && double(timestamps_[right] - origin) < t)
            ++right;
        const double leftTime = double(timestamps_[right - 1] - origin);
        const double interval = double(timestamps_[right] - timestamps_[right - 1]);
        const double fraction = std::clamp((t - leftTime) / interval, 0., 1.);
        a[i] = values_[right - 1] + fraction * (values_[right] - values_[right - 1]);
        mean += a[i].real();
    }
    mean /= size_;
    for (size_t i = 0; i < size_; ++i) {
        const double w = .5 - .5 * std::cos(2 * pi * i / (size_ - 1));
        sum += w;
        a[i] = (a[i].real() - mean) * w;
    }
    for (size_t i = 1, j = 0; i < size_; ++i) {
        size_t bit = size_ >> 1;
        for (; j & bit; bit >>= 1)
            j ^= bit;
        j ^= bit;
        if (i < j)
            std::swap(a[i], a[j]);
    }
    for (size_t len = 2; len <= size_; len <<= 1) {
        auto wlen = std::polar(1.0, -2 * pi / len);
        for (size_t i = 0; i < size_; i += len) {
            std::complex<double> w = 1;
            for (size_t j = 0; j < len / 2; ++j) {
                auto u = a[i + j], v = a[i + j + len / 2] * w;
                a[i + j] = u + v;
                a[i + j + len / 2] = u - v;
                w *= wlen;
            }
        }
    }
    const double effectiveFps = 1e9 * (size_ - 1) / double(timestamps_.back() - timestamps_.front());
    for (size_t i = 0; i <= size_ / 2; ++i) {
        double f = i * effectiveFps / size_, v = std::abs(a[i]) * (i && i < size_ / 2 ? 2 : 1) / sum;
        r.frequency.push_back(f);
        r.amplitude.push_back(v);
    }
    // Require a resolved local maximum; a flank from a stronger out-of-band
    // oscillation, a flat signal, or sub-floor leakage cannot establish a peak.
    auto noise = r.amplitude;
    auto median = noise.begin() + noise.size() / 2;
    std::nth_element(noise.begin(), median, noise.end());
    const double threshold =
        std::max({1e-4, 5. * (*median), .001 * (*std::max_element(noise.begin(), noise.end()))});
    for (size_t i = 1; i + 1 < r.amplitude.size(); ++i) {
        const double v = r.amplitude[i];
        if (r.frequency[i] >= low && r.frequency[i] <= high && v > threshold && v > r.peakAmplitude &&
            v > r.amplitude[i - 1] && v >= r.amplitude[i + 1]) {
            r.peakValid = true;
            r.peakAmplitude = v;
            r.peak = r.frequency[i];
        }
    }
    r.ready = true;
    return r;
}
} // namespace vr::touch
