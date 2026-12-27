/* SPDX-License-Identifier: Apache-2.0 */
#ifndef LANGUAGEPACKCLIENT_H
#define LANGUAGEPACKCLIENT_H

#include "languagepackcatalogue.h"

#include <QNetworkAccessManager>
#include <QTimer>
#include <QVariantList>

#include <functional>

class LanguagePackClient : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QVariantList languages READ languages NOTIFY languagesChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY stateChanged)
    Q_PROPERTY(bool failed READ failed NOTIFY stateChanged)

public:
    explicit LanguagePackClient(QObject *parent = nullptr);
    ~LanguagePackClient() override;

    QVariantList languages() const;
    bool busy() const { return m_reply != nullptr; }
    bool failed() const { return m_failed; }

    Q_INVOKABLE QString canonicalLocale(const QString &locale) const;
    Q_INVOKABLE void load(const QString &revision, const QString &preferredLocale);
    Q_INVOKABLE void download(const QString &packId);

signals:
    void languagesChanged();
    void stateChanged();
    void packReady(const QString &path);

private:
    using Handler = std::function<void(const QByteArray &)>;
    void fetch(const QUrl &url, int limit, Handler handler, int redirects = 0);
    void cancel();

    QNetworkAccessManager m_network;
    QNetworkReply *m_reply = nullptr;
    QTimer m_timeout;
    QByteArray m_data;
    QList<LanguagePackCatalogue::Pack> m_packs;
    bool m_failed = false;
};

#endif
