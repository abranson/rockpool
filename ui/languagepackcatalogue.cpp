/* SPDX-License-Identifier: Apache-2.0 */
#include "languagepackcatalogue.h"

#include <QDateTime>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>
#include <algorithm>

namespace LanguagePackCatalogue {

QString canonicalLocale(const QString &locale)
{
    const QString normalized = locale.toLower().replace(QLatin1Char('-'), QLatin1Char('_'));
    if (normalized == QStringLiteral("ca"))
        return QStringLiteral("ca_es");
    if (normalized == QStringLiteral("bg"))
        return QStringLiteral("bg_bg");
    if (normalized == QStringLiteral("zh_tw"))
        return QStringLiteral("zh_hant");
    if (normalized == QStringLiteral("ar_sa"))
        return QStringLiteral("ar_aa");
    return normalized;
}

namespace {

bool readPack(const QJsonObject &object, const QString &release, Pack *pack)
{
    static const QRegularExpression localePattern(QStringLiteral("^[A-Za-z][A-Za-z0-9_@.-]*\\z"));
    static const QRegularExpression hashPattern(QStringLiteral("^[a-f0-9]{64}\\z"));
    const QString hash = object.value(QStringLiteral("sha256")).toString();
    const QString url = object.value(QStringLiteral("url")).toString();
    pack->locale = object.value(QStringLiteral("locale")).toString();
    pack->name = object.value(QStringLiteral("name")).toString();
    pack->nativeName = object.value(QStringLiteral("nativeName")).toString();
    pack->version = object.value(QStringLiteral("version")).toInt();
    pack->size = object.value(QStringLiteral("size")).toInt();
    pack->url = QUrl(url, QUrl::StrictMode);
    if (!localePattern.match(pack->locale).hasMatch() || !hashPattern.match(hash).hasMatch()
            || pack->name.trimmed().isEmpty() || pack->nativeName.trimmed().isEmpty()
            || pack->version < 1 || pack->version > 65535
            || pack->size < 1 || pack->size > 16 * 1024 * 1024
            || !pack->url.isValid() || pack->url.scheme() != QStringLiteral("https")
            || pack->url.host().isEmpty() || !pack->url.userInfo().isEmpty())
        return false;
    pack->sha256 = QByteArray::fromHex(hash.toLatin1());

    if (release.isEmpty()) {
        const QJsonValue hardware = object.value(QStringLiteral("hardware"));
        if (!hardware.isUndefined() && !hardware.isNull() && !hardware.isString())
            return false;
        pack->hardware = hardware.toString();
        return true;
    }

    const QString expected = QStringLiteral("https://github.com/coredevices/pebbleos-translations/releases/download/")
            + release + QLatin1Char('/') + pack->locale + QStringLiteral(".pbl");
    const int translated = object.value(QStringLiteral("translatedStrings")).toInt(-1);
    const int total = object.value(QStringLiteral("totalStrings")).toInt(-1);
    const QDateTime updated = QDateTime::fromString(object.value(QStringLiteral("updatedAt")).toString(),
                                                   Qt::ISODate);
    const QString translationUrl = object.value(QStringLiteral("translationUrl")).toString();
    return url == expected && translated >= 0 && translated <= total
            && translationUrl.startsWith(QStringLiteral("https://translate.repebble.com/"))
            && updated.isValid() && updated.timeSpec() != Qt::LocalTime;
}

bool isCoreRevision(const QString &revision)
{
    return revision.startsWith(QStringLiteral("asterix"))
            || revision.startsWith(QStringLiteral("obelix"))
            || revision.startsWith(QStringLiteral("getafix"))
            || revision.startsWith(QStringLiteral("qemu_"));
}

int priority(const Pack &pack, const QString &preferred)
{
    if (canonicalLocale(pack.locale) == preferred)
        return 0;
    return pack.locale.left(2).toLower() == preferred.left(2) ? 1 : 2;
}

}

bool parse(const QByteArray &data, const QString &revision,
           const QString &preferredLocale, QList<Pack> *packs)
{
    packs->clear();
    const QJsonObject root = QJsonDocument::fromJson(data).object();
    const QString release = root.value(QStringLiteral("release")).toString();
    const QJsonValue published = root.value(QStringLiteral("languages"));
    const QJsonValue legacy = root.value(QStringLiteral("legacyLanguages"));
    static const QRegularExpression releasePattern(QStringLiteral("^packs-[A-Za-z0-9._-]+\\z"));
    if (root.value(QStringLiteral("schemaVersion")).toInt() != 1
            || !releasePattern.match(release).hasMatch() || !published.isArray()
            || (!legacy.isUndefined() && !legacy.isArray()))
        return false;

    QList<Pack> current;
    QSet<QString> publishedLocales;
    for (const QJsonValue &value : published.toArray()) {
        Pack pack;
        if (!readPack(value.toObject(), release, &pack))
            return false;
        const QString code = canonicalLocale(pack.locale);
        if (publishedLocales.contains(code))
            return false;
        publishedLocales.insert(code);
        current.append(pack);
    }

    const bool core = isCoreRevision(revision);
    const QString fallback = core ? QStringLiteral("silk") : revision;
    QList<Pack> archive;
    QSet<QString> legacyIds;
    QSet<QString> exactLocales;
    for (const QJsonValue &value : legacy.toArray()) {
        Pack pack;
        if (!readPack(value.toObject(), QString(), &pack))
            return false;
        const QString id = pack.locale + QLatin1Char(':') + pack.hardware
                + QLatin1Char(':') + QString::fromLatin1(pack.sha256.toHex());
        if (legacyIds.contains(id))
            return false;
        legacyIds.insert(id);
        if (pack.hardware == revision)
            exactLocales.insert(canonicalLocale(pack.locale));
        if (pack.hardware == revision || pack.hardware.isNull() || pack.hardware == fallback)
            archive.append(pack);
    }

    // Version sequences differ between sources. Keep variants from the preferred
    // source (e.g. both Japanese packs), favouring exact hardware in the archive.
    QSet<QString> legacyLocales;
    for (const Pack &pack : archive) {
        const QString code = canonicalLocale(pack.locale);
        if ((pack.hardware != revision && exactLocales.contains(code))
                || (core && publishedLocales.contains(code)))
            continue;
        legacyLocales.insert(code);
        packs->append(pack);
    }
    for (const Pack &pack : current) {
        if (!legacyLocales.contains(canonicalLocale(pack.locale)))
            packs->append(pack);
    }

    const QString preferred = canonicalLocale(preferredLocale);
    std::stable_sort(packs->begin(), packs->end(), [&preferred](const Pack &a, const Pack &b) {
        const int left = priority(a, preferred);
        const int right = priority(b, preferred);
        return left == right ? a.name < b.name : left < right;
    });
    return !packs->isEmpty();
}

}
