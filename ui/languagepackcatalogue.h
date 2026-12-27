/* SPDX-License-Identifier: Apache-2.0 */
#ifndef LANGUAGEPACKCATALOGUE_H
#define LANGUAGEPACKCATALOGUE_H

#include <QByteArray>
#include <QList>
#include <QString>
#include <QUrl>

namespace LanguagePackCatalogue {

struct Pack {
    QString locale;
    QString name;
    QString nativeName;
    int version;
    QString hardware;
    QUrl url;
    QByteArray sha256;
    int size;
};

QString canonicalLocale(const QString &locale);
bool parse(const QByteArray &data, const QString &revision,
           const QString &preferredLocale, QList<Pack> *packs);

}

#endif
