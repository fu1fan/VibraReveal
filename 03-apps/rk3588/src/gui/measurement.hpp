#pragma once
#include "frame.hpp"
#include <cstddef>
#include <deque>
#include <optional>
#include <vector>
namespace vr::touch {
struct SamplePoint {
    uint32_t x, y;
    double reference, gx, gy;
};
struct SpectrumResult {
    std::vector<double> frequency, amplitude;
    double peak = 0, peakAmplitude = 0;
    size_t samples = 0;
    bool ready = false, peakValid = false;
};
struct EdgeSample {
    double displacement = 0, quality = 0, inlierFraction = 0;
    bool valid = false;
};
// Local affine brightness fit of an edge and its flanks. Displacement is normal
// to the frozen edge; quality describes fit residuals, not a probability.
// Units are source pixels, not millimetres or calibrated physical displacement.
class EdgeSignal {
  public:
    void setReference(const Frame &, const std::vector<uint8_t> &edge, double x, double y,
                      unsigned radius = 24);
    EdgeSample evaluate(const Frame &) const;
    double measure(const Frame &f) const { return evaluate(f).displacement; }
    double alignment(const EdgeSignal &other) const { return nx_ * other.nx_ + ny_ * other.ny_; }
    uint32_t anchorX() const { return bx_; }
    uint32_t anchorY() const { return by_; }
    bool valid() const { return !points_.empty(); }
    const std::vector<SamplePoint> &points() const { return points_; }

  private:
    std::vector<SamplePoint> points_;
    uint32_t width_ = 0, height_ = 0, bits_ = 0;
    uint32_t bx_ = 0, by_ = 0;
    double nx_ = 0, ny_ = 0;
    struct FitPoint {
        uint32_t x, y;
        double reference, gradient;
    };
    std::vector<FitPoint> fit_;
    double meanReference_ = 0, meanGradient_ = 0, referenceEnergy_ = 0, gradientEnergy_ = 0, crossEnergy_ = 0;
};
class EdgeMeasurement {
  public:
    void setReference(const Frame &f, const std::vector<uint8_t> &edges, double x, double y);
    void setBackground(const Frame &f, const std::vector<uint8_t> &edges, double x, double y);
    void clearBackground() { background_.reset(); }
    bool valid() const { return target_.valid(); }
    const std::vector<SamplePoint> &points() const { return target_.points(); }
    const std::optional<EdgeSignal> &background() const { return background_; }
    EdgeSample evaluate(const Frame &) const;
    double measure(const Frame &f) const { return evaluate(f).displacement; }

  private:
    EdgeSignal target_;
    std::optional<EdgeSignal> background_;
};
class Spectrum {
  public:
    explicit Spectrum(double fps = 60, size_t size = 256);
    void reset(double fps);
    void append(double value, uint64_t timestamp);
    SpectrumResult result(double low, double high) const;

  private:
    double fps_;
    size_t size_;
    uint64_t last_ = 0;
    std::deque<double> values_;
    std::deque<uint64_t> timestamps_;
};
double pixel(const Frame &, uint32_t x, uint32_t y);
} // namespace vr::touch
