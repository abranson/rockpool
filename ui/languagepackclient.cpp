/* SPDX-License-Identifier: Apache-2.0 */
#include "languagepackclient.h"

#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLocale>
#include <QNetworkReply>
#include <QSaveFile>
#include <QStandardPaths>

namespace {
const int manifestLimit = 1024 * 1024;
const QUrl manifestUrl(QStringLiteral("https://github.com/coredevices/pebbleos-translations/releases/latest/download/manifest.json"));

QString cachePath(const QString &name)
{
    const QString cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (cache.isEmpty())
        return QString();
    return cache + QStringLiteral("/languages/") + name;
}

QByteArray readCache(const QString &path, int limit)
{
    QFile file(path);
    if (path.isEmpty() || !file.open(QIODevice::ReadOnly) || file.size() > limit)
        return QByteArray();
    return file.read(limit + 1);
}

bool saveCache(const QString &path, const QByteArray &data)
{
    QSaveFile file(path);
    return !path.isEmpty() && QDir().mkpath(QFileInfo(path).absolutePath())
            && file.open(QIODevice::WriteOnly) && file.write(data) == data.size() && file.commit();
}

bool verified(const LanguagePackCatalogue::Pack &pack, const QByteArray &data)
{
    return data.size() == pack.size && QCryptographicHash::hash(data, QCryptographicHash::Sha256) == pack.sha256;
}

QString nativeNameForPack(const LanguagePackCatalogue::Pack &pack)
{
    const QString nativeName = pack.nativeName.trimmed();
    const QString englishName = pack.name.trimmed();
    // Some published packs repeat the English name in both fields.
    if (nativeName.compare(englishName, Qt::CaseInsensitive) != 0)
        return nativeName;
    const QLocale locale(pack.locale);
    if (locale.language() == QLocale::C || locale.language() == QLocale::English)
        return englishName;
    const QString localName = locale.nativeLanguageName();
    return localName.isEmpty() ? englishName : localName;
}
}

LanguagePackClient::LanguagePackClient(QObject *parent)
    : QObject(parent)
{
    m_timeout.setSingleShot(true);
    connect(&m_timeout, &QTimer::timeout, this, [this]() {
        if (m_reply)
            m_reply->abort();
    });
}

LanguagePackClient::~LanguagePackClient()
{
    cancel();
}

QString LanguagePackClient::canonicalLocale(const QString &locale) const
{
    return LanguagePackCatalogue::canonicalLocale(locale);
}

QVariantList LanguagePackClient::languages() const
{
    QVariantList result;
    for (const auto &pack : m_packs) {
        const QString nativeName = nativeNameForPack(pack);
        const QString englishName = pack.name.trimmed();
        const bool sameName = nativeName.compare(englishName, Qt::CaseInsensitive) == 0;
        result.append(QVariantMap{
            {QStringLiteral("packId"), QString::fromLatin1(pack.sha256.toHex())},
            {QStringLiteral("code"), canonicalLocale(pack.locale)},
            {QStringLiteral("nativeName"), sameName ? englishName : nativeName},
            {QStringLiteral("englishName"), sameName ? QString() : englishName},
            {QStringLiteral("name"), sameName ? englishName : nativeName + QStringLiteral(" — ") + englishName},
            {QStringLiteral("version"), pack.version}
        });
    }
    return result;
}

void LanguagePackClient::load(const QString &revision, const QString &preferredLocale)
{
    cancel();
    m_packs.clear();
    m_failed = false;
    emit languagesChanged();
    if (!revision.isEmpty() && revision != QStringLiteral("unknown")) {
        m_timeout.start(10000);
        fetch(manifestUrl, manifestLimit, [this, revision, preferredLocale](const QByteArray &data) {
            const QString path = cachePath(QStringLiteral("manifest.json"));
            if (LanguagePackCatalogue::parse(data, revision, preferredLocale, &m_packs)) {
                saveCache(path, data);
            } else {
                m_failed = !LanguagePackCatalogue::parse(readCache(path, manifestLimit), revision,
                                                        preferredLocale, &m_packs);
            }
            emit languagesChanged();
        });
    }
    emit stateChanged();
}

void LanguagePackClient::download(const QString &packId)
{
    if (busy())
        return;

    for (const auto &pack : m_packs) {
        if (packId != QString::fromLatin1(pack.sha256.toHex()))
            continue;

        // The daemon opens the file asynchronously. Different packs must never share a path.
        const QString path = cachePath(packId + QStringLiteral(".pbl"));
        m_failed = false;
        if (verified(pack, readCache(path, pack.size))) {
            emit stateChanged();
            emit packReady(path);
            return;
        }

        m_timeout.start(30000);
        fetch(pack.url, pack.size, [this, pack, path](const QByteArray &data) {
            m_failed = !verified(pack, data) || !saveCache(path, data);
            if (!m_failed)
                emit packReady(path);
        });
        emit stateChanged();
        return;
    }
}

void LanguagePackClient::cancel()
{
    m_timeout.stop();
    if (m_reply) {
        disconnect(m_reply, nullptr, this, nullptr);
        m_reply->abort();
        m_reply->deleteLater();
        m_reply = nullptr;
    }
    m_data.clear();
}

void LanguagePackClient::fetch(const QUrl &url, int limit, Handler handler, int redirects)
{
    QNetworkRequest request(url);
#if QT_VERSION >= QT_VERSION_CHECK(5, 9, 0)
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
#else
    request.setAttribute(QNetworkRequest::FollowRedirectsAttribute, false);
#endif
    request.setAttribute(QNetworkRequest::CookieLoadControlAttribute, QNetworkRequest::Manual);
    request.setAttribute(QNetworkRequest::CookieSaveControlAttribute, QNetworkRequest::Manual);
    auto *reply = m_network.get(request);
    m_reply = reply;
    reply->setReadBufferSize(limit + 1);
    connect(reply, &QNetworkReply::readyRead, this, [this, reply, limit]() {
        m_data += reply->read(limit + 1 - m_data.size());
        if (m_data.size() > limit)
            reply->abort();
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, limit, handler, redirects]() {
        reply->deleteLater();
        m_reply = nullptr;
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QUrl redirect = reply->attribute(QNetworkRequest::RedirectionTargetAttribute).toUrl();
        if (reply->error() == QNetworkReply::NoError && status >= 300 && status < 400
                && !redirect.isEmpty() && redirects < 5) {
            const QUrl target = reply->url().resolved(redirect);
            if (target.isValid() && target.scheme() == QStringLiteral("https")
                    && !target.host().isEmpty() && target.userInfo().isEmpty()) {
                m_data.clear();
                fetch(target, limit, handler, redirects + 1);
                return;
            }
        }
        m_timeout.stop();
        QByteArray data;
        if (reply->error() == QNetworkReply::NoError && status == 200) {
            m_data += reply->read(limit + 1 - m_data.size());
            if (m_data.size() <= limit)
                data.swap(m_data);
        }
        m_data.clear();
        handler(data);
        emit stateChanged();
    });
}
