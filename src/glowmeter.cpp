#include "glowmeter.h"

#include <cmath>

GlowMeter::GlowMeter(const QString &socketPath) : m_socketPath(socketPath) {
    m_socket.connectToServer(m_socketPath);
}

void GlowMeter::feed(QByteArrayView pcm) {
    // QAudioSource supplies mono, signed little-endian 16-bit PCM at 16 kHz.
    // Carry a partial sample across readyRead boundaries.
    constexpr int windowSamples = 16000 * 70 / 1000;
    for (char byte : pcm) {
        if (m_lowByte < 0) {
            m_lowByte = static_cast<quint8>(byte);
            continue;
        }
        const int sample = m_lowByte + 256 * static_cast<qint8>(byte);
        m_lowByte = -1;
        m_sumSquares += sample * sample;
        if (++m_count < windowSamples)
            continue;

        const double meanSquare = double(m_sumSquares) / windowSamples;
        m_count = 0;
        m_sumSquares = 0;
        // A cold overlay may start after the recorder. Never wait for it or
        // queue stale peaks behind a slow reader on the capture thread.
        if (m_socket.state() == QLocalSocket::UnconnectedState)
            m_socket.connectToServer(m_socketPath);
        if (m_socket.state() != QLocalSocket::ConnectedState || m_socket.bytesToWrite() > 0)
            continue;

        const double db = 10.0 * std::log10(qMax(1.0, meanSquare) / (32768.0 * 32768.0));
        const double level = qBound(0.0, (db + 55.0) / 50.0, 1.0);
        m_socket.write("{\"level\":" + QByteArray::number(level, 'f', 3) + "}\n");
    }
}
