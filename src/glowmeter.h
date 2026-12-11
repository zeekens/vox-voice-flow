#pragma once

#include <QByteArrayView>
#include <QLocalSocket>

// One per Windows capture. The overlay gets a single normalized loudness
// value per window, never audio samples or the recording path.
class GlowMeter {
public:
    explicit GlowMeter(const QString &socketPath);
    void feed(QByteArrayView pcm);

private:
    const QString m_socketPath;
    QLocalSocket m_socket;
    qint64 m_sumSquares = 0;
    int m_count = 0;
    int m_lowByte = -1;
};
