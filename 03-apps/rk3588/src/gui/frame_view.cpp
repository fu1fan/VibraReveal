#include "frame_view.hpp"
#include <QPainter>
#include <QPainterPath>
#include <algorithm>
namespace vr::touch {
FrameView::FrameView(QQuickItem *parent) : QQuickPaintedItem(parent) {
    setAntialiasing(false);
    setFillColor(Qt::transparent);
}
void FrameView::setController(Controller *c) {
    if (controller_)
        disconnect(controller_, nullptr, this, nullptr);
    controller_ = c;
    if (c)
        connect(c, &Controller::frameChanged, this, [this] {
            const auto size = controller_->image(channel_).size();
            if (sourceSize_ != size) {
                sourceSize_ = size;
                ++viewRevision_;
                emit viewTransformChanged();
            }
            update();
        });
    emit controllerChanged();
    update();
}
QRectF FrameView::imageRect() const {
    if (!controller_)
        return {};
    const auto image = controller_->image(channel_);
    if (image.isNull())
        return {};
    const qreal scale = native_ ? 1 : std::min(width() / image.width(), height() / image.height());
    const QSizeF size(image.width() * scale, image.height() * scale);
    const qreal mx = std::max(0., (size.width() - width()) / 2),
                my = std::max(0., (size.height() - height()) / 2);
    return QRectF(QPointF((width() - size.width()) / 2 + std::clamp(pan_.x(), -mx, mx),
                          (height() - size.height()) / 2 + std::clamp(pan_.y(), -my, my)),
                  size);
}
QPointF FrameView::toSource(qreal x, qreal y) const {
    const auto r = imageRect();
    if (r.isEmpty() || !controller_)
        return {-1, -1};
    const auto image = controller_->image(channel_);
    return {std::clamp((x - r.x()) * image.width() / r.width(), 0., double(image.width() - 1)),
            std::clamp((y - r.y()) * image.height() / r.height(), 0., double(image.height() - 1))};
}
QPointF FrameView::toView(qreal x, qreal y) const {
    const auto r = imageRect();
    if (r.isEmpty() || !controller_)
        return {};
    auto image = controller_->image(channel_);
    return {r.x() + x * r.width() / image.width(), r.y() + y * r.height() / image.height()};
}
void FrameView::panBy(qreal dx, qreal dy) {
    if (!native_)
        return;
    const auto previous = pan_;
    pan_ += QPointF(dx, dy);
    const auto image = controller_ ? controller_->image(channel_) : QImage();
    const qreal mx = std::max(0., (image.width() - width()) / 2),
                my = std::max(0., (image.height() - height()) / 2);
    pan_.setX(std::clamp(pan_.x(), -mx, mx));
    pan_.setY(std::clamp(pan_.y(), -my, my));
    if (pan_ != previous) {
        ++viewRevision_;
        emit viewTransformChanged();
        update();
    }
}
void FrameView::geometryChanged(const QRectF &geometry, const QRectF &previous) {
    QQuickPaintedItem::geometryChanged(geometry, previous);
    if (geometry.size() != previous.size()) {
        ++viewRevision_;
        emit viewTransformChanged();
        update();
    }
}
void FrameView::paint(QPainter *p) {
    if (!controller_)
        return;
    if (channel_ == 2) {
        const auto data = controller_->spectrum();
        p->setPen(QColor("#414e60"));
        QFont font = p->font();
        font.setPixelSize(13);
        p->setFont(font);
        const auto state = controller_->state();
        const double scale = state[state["tool"].toString()=="result" ? "resultScale" : "mmPerPixel"].toDouble();
        const QString unit = scale > 0 ? "mm" : "px";
        const double spacing = data.size()>1 ? data[1].toMap()["frequency"].toDouble() : 0;
        p->drawText(QRectF(0, 0, width(), 20), "位移幅值 / "+unit+
                    (spacing>0 ? QString(" · Δf %1 Hz").arg(spacing,0,'g',3) : QString()));
        QRectF plot(36, 25, std::max(1., width() - 45), std::max(1., height() - 49));
        p->setPen(QColor("#a7b2c0"));
        p->drawLine(plot.bottomLeft(), plot.bottomRight());
        p->drawLine(plot.bottomLeft(), plot.topLeft());
        if (data.empty()) {
            p->setPen(QColor("#151a22"));
            p->drawText(plot, Qt::AlignCenter,
                        controller_->state()["tool"].toString() == "offline" &&
                                !controller_->state()["offlineBusy"].toBool()
                            ? "片段样本不足一窗"
                            : "积累连续样本…");
            return;
        }
        double max = 1e-6, frequency = data.last().toMap()["frequency"].toDouble();
        for (const auto &item : data)
            max = std::max(max, item.toMap()["amplitude"].toDouble());
        QPainterPath path;
        bool first = true;
        for (const auto &item : data) {
            auto value = item.toMap();
            QPointF pt(plot.x() + value["frequency"].toDouble() / frequency * plot.width(),
                       plot.bottom() - value["amplitude"].toDouble() / max * plot.height());
            if (first)
                path.moveTo(pt);
            else
                path.lineTo(pt);
            first = false;
        }
        p->setPen(QPen(QColor("#075ac5"), 2));
        p->drawPath(path);
        p->setPen(QColor("#414e60"));
        p->drawText(QRectF(0, plot.y() - 6, 32, 20), Qt::AlignRight, QString::number(max*(scale>0?scale:1.), 'g', 2));
        p->drawText(QRectF(plot.x(), plot.bottom() + 3, 30, 20), "0");
        p->drawText(QRectF(plot.right() - 60, plot.bottom() + 3, 60, 20), Qt::AlignRight,
                    QString::number(frequency, 'g', 3) + " Hz");
        return;
    }
    const auto image = controller_->image(channel_);
    if (image.isNull()) {
        p->setPen(QColor("#f4f7fc"));
        p->drawText(boundingRect(), Qt::AlignCenter, "等待图像");
        return;
    }
    const auto r = imageRect();
    p->setRenderHint(QPainter::SmoothPixmapTransform, !native_);
    p->drawImage(r, image);
    if (channel_ == 0) {
        auto overlay = controller_->overlay();
        if (overlay.size() == image.size())
            p->drawImage(r, overlay);
        const auto state = controller_->state();
        const auto tool = state["tool"].toString();
        if (tool == "select" && state["mmPerPixel"].toDouble()>0) {
            const auto a=state["scaleA"].toPointF(), b=state["scaleB"].toPointF();
            const QPointF first=toView(a.x(),a.y()), second=toView(b.x(),b.y());
            p->save();
            p->setClipRect(r.intersected(boundingRect()));
            p->setPen(QPen(QColor("#ffd046"),2));
            p->drawLine(first,second);
            p->drawEllipse(first,4,4);
            p->drawEllipse(second,4,4);
            p->restore();
        }
        const bool result = tool == "result";
        const QRect roi = state[result ? "resultRoi" : "roi"].toRect();
        const bool selected = (state["edgeReady"].toBool() || state["regionReady"].toBool()) &&
                              (tool == "select" || tool == "preview" || tool == "magnify" ||
                               tool == "replay" || tool == "offline");
        if (state["mode"].toString() == "local" && roi.isValid() && (result || selected)) {
            const QRectF box(toView(roi.x(), roi.y()),
                             toView(roi.x()+roi.width(), roi.y()+roi.height()));
            p->save();
            p->setClipRect(r.intersected(boundingRect()));
            p->setBrush(Qt::NoBrush);
            p->setPen(QPen(QColor("#101720"), 4));
            p->drawRect(box);
            p->setPen(QPen(QColor("#ff453a"), 2));
            p->drawRect(box);
            QFont font = p->font();
            font.setPixelSize(14);
            p->setFont(font);
            const QString label = QString("视频放大 · %1 × %2 px").arg(roi.width()).arg(roi.height());
            const qreal labelWidth = p->fontMetrics().horizontalAdvance(label)+16;
            const QRectF badge(std::clamp(box.left(), r.left(), std::max(r.left(), r.right()-labelWidth)),
                               std::max(r.top(), box.top()-26), labelWidth, 24);
            p->fillRect(badge, QColor("#a51d18"));
            p->setPen(Qt::white);
            p->drawText(badge, Qt::AlignCenter, label);
            p->restore();
        }
    }
}
} // namespace vr::touch
