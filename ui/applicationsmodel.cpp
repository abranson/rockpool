#include "applicationsmodel.h"

#include <QDebug>
#include <QRegularExpression>
#include <QUrl>
#include <QUrlQuery>


ApplicationsModel::ApplicationsModel(QObject *parent):
    QAbstractListModel(parent)
{
}

int ApplicationsModel::rowCount(const QModelIndex &parent) const
{
    Q_UNUSED(parent)
    return m_apps.count();
}

QVariant ApplicationsModel::data(const QModelIndex &index, int role) const
{
    switch (role) {
    case RoleStoreId:
        return m_apps.at(index.row())->storeId();
    case RoleUuid:
        return m_apps.at(index.row())->uuid();
    case RoleName:
        return m_apps.at(index.row())->name();
    case RoleIcon:
        return m_apps.at(index.row())->icon();
    case RoleVendor:
        return m_apps.at(index.row())->vendor();
    case RoleVersion:
        return m_apps.at(index.row())->version();
    case RoleIsWatchFace:
        return m_apps.at(index.row())->isWatchFace();
    case RoleIsPlugin:
        return m_apps.at(index.row())->isPlugin();
    case RoleIsSystemApp:
        return m_apps.at(index.row())->isSystemApp();
    case RoleHasSettings:
        return m_apps.at(index.row())->hasSettings();
    case RoleDescription:
        return m_apps.at(index.row())->description();
    case RoleHearts:
        return m_apps.at(index.row())->hearts();
    case RoleCategory:
        return m_apps.at(index.row())->category();
    case RoleGroupId:
        return m_apps.at(index.row())->groupId();
    case RoleCollection:
        return m_apps.at(index.row())->collection();
    case RoleHasCompanion:
        return m_apps.at(index.row())->companion();
    case RoleChangeLog:
        return m_apps.at(index.row())->changeLog();
    case RoleLatest:
        return m_apps.at(index.row())->latest();
    case RoleCompatibility:
        return m_apps.at(index.row())->compatibility();
    case RoleStoreSource:
        return m_apps.at(index.row())->storeSource();
    case RoleUpdateStoreSource:
        return m_apps.at(index.row())->updateStoreSource();
    case RoleSwitchAvailable:
        return m_apps.at(index.row())->switchAvailable();
    }

    return QVariant();
}

QHash<int, QByteArray> ApplicationsModel::roleNames() const
{
    QHash<int, QByteArray> roles;
    roles.insert(RoleStoreId, "storeId");
    roles.insert(RoleUuid, "uuid");
    roles.insert(RoleName, "name");
    roles.insert(RoleIcon, "icon");
    roles.insert(RoleVendor, "vendor");
    roles.insert(RoleVersion, "version");
    roles.insert(RoleIsWatchFace, "isWatchFace");
    roles.insert(RoleIsPlugin, "isPlugin");
    roles.insert(RoleIsSystemApp, "isSystemApp");
    roles.insert(RoleHasSettings, "hasSettings");
    roles.insert(RoleDescription, "description");
    roles.insert(RoleHearts, "hearts");
    roles.insert(RoleCategory, "category");
    roles.insert(RoleGroupId, "groupId");
    roles.insert(RoleCollection, "collection");
    roles.insert(RoleHasCompanion, "companion");
    roles.insert(RoleChangeLog,"changeLog");
    roles.insert(RoleLatest,"latest");
    roles.insert(RoleCompatibility,"compatibility");
    roles.insert(RoleStoreSource, "storeSource");
    roles.insert(RoleUpdateStoreSource, "updateStoreSource");
    roles.insert(RoleSwitchAvailable, "switchAvailable");
    return roles;
}

void ApplicationsModel::clear()
{
    beginResetModel();
    qDeleteAll(m_apps);
    m_apps.clear();
    endResetModel();
    m_groupNames.clear();
    m_groupLinks.clear();
    m_groupIcons.clear();
    m_links.clear();
    m_linkNames.clear();
    m_linkQueries.clear();
    m_linkPages.clear();
    emit linksChanged();
    emit changed();
}

void ApplicationsModel::insert(AppItem *item)
{
    item->setParent(this);
    beginInsertRows(QModelIndex(), rowCount(), rowCount());
    m_apps.append(item);
    connect(item, &AppItem::heartsChanged, this, [this, item]() {
        const QModelIndex changedIndex = index(m_apps.indexOf(item));
        emit dataChanged(changedIndex, changedIndex, QVector<int>() << RoleHearts);
    });
    endInsertRows();
    emit changed();
}

void ApplicationsModel::insertGroup(const QString &id, const QString &name, const QString &link, const QString &icon)
{
    m_groupNames[id] = name;
    m_groupLinks[id] = link;
    m_groupIcons[id] = icon;
}

AppItem *ApplicationsModel::get(int index) const
{
    if (index >= 0 && index < m_apps.count()) {
        return m_apps.at(index);
    }
    return nullptr;
}

AppItem *ApplicationsModel::findByStoreId(const QString &storeId) const
{
    foreach (AppItem *item, m_apps) {
        if (item->storeId() == storeId) {
            return item;
        }
    }
    return nullptr;
}

AppItem *ApplicationsModel::findByUuid(const QString &uuid) const
{
    foreach (AppItem *item, m_apps) {
        if (item->uuid() == uuid) {
            return item;
        }
    }
    return nullptr;
}

bool ApplicationsModel::contains(const QString &storeId) const
{
    foreach (AppItem* item, m_apps) {
        if (item->storeId() == storeId) {
            return true;
        }
    }
    return false;
}

bool ApplicationsModel::containsApp(const QString &storeId, const QString &uuid) const
{
    return (!uuid.isEmpty() && findByUuid(uuid)) || contains(storeId);
}

int ApplicationsModel::indexOf(AppItem *item) const
{
    return m_apps.indexOf(item);
}

QString ApplicationsModel::groupName(const QString &groupId) const
{
    return m_groupNames.value(groupId);
}

QString ApplicationsModel::groupLink(const QString &groupId) const
{
    return m_groupLinks.value(groupId);
}

QString ApplicationsModel::groupIcon(const QString &groupId) const
{
    return m_groupIcons.value(groupId);
}

QString ApplicationsModel::linkName(const QString &link) const
{
    return m_linkNames.value(link);
}

QString ApplicationsModel::linkQuery(const QString &link) const
{
    return m_linkQueries.value(link);
}

int ApplicationsModel::linkPage(const QString &link) const
{
    return m_linkPages.value(link);
}

QStringList ApplicationsModel::links() const
{
    return m_links;
}

void ApplicationsModel::addLink(const QString &link, const QString &name)
{
    m_links.append(link);
    m_linkNames[link] = name;
    m_linkQueries[link] = "";
    m_linkPages[link] = 0;
    emit linksChanged();
}

void ApplicationsModel::addLink(const QString &link, const QString &name, const QString &query, const int page)
{
    m_links.append(link);
    m_linkNames[link] = name;
    m_linkQueries[link] = query;
    m_linkPages[link] = page;
    emit linksChanged();
}

void ApplicationsModel::move(int from, int to)
{
    if (from < 0 || to < 0) {
        return;
    }
    if (from >= m_apps.count() || to >= m_apps.count()) {
        return;
    }
    if (from == to) {
        return;
    }
    int newModelIndex = to > from ? to + 1 : to;
    beginMoveRows(QModelIndex(), from, from, QModelIndex(), newModelIndex);

    m_apps.move(from, to);
    QStringList appList;
    foreach (const AppItem *item, m_apps) {
        appList << item->name();
    }
    endMoveRows();
}

void ApplicationsModel::commitMove()
{
    emit appsSorted();
}

AppItem::AppItem(QObject *parent):
    QObject(parent)
{

}

QString AppItem::storeId() const
{
    return m_storeId;
}

QString AppItem::uuid() const
{
    return m_uuid;
}

QString AppItem::name() const
{
    return m_name;
}

QString AppItem::icon() const
{
    return m_icon;
}

QString AppItem::vendor() const
{
    return m_vendor;
}

QString AppItem::version() const
{
    return m_version;
}

QString AppItem::description() const
{
    return m_description;
}

int AppItem::hearts() const
{
    return m_hearts;
}

QStringList AppItem::screenshotImages() const
{
    return m_screenshotImages;
}

bool AppItem::isWatchFace() const
{
    return m_isWatchFace;
}

bool AppItem::isSystemApp() const
{
    return m_isSystemApp;
}

bool AppItem::hasSettings() const
{
    return m_hasSettings;
}

bool AppItem::companion() const
{
    return m_companion;
}

QString AppItem::category() const
{
    return m_category;
}
QString AppItem::collection() const
{
    return m_collection;
}
QString AppItem::groupId() const
{
    return m_groupIds.value(m_groupKind,"");
}
QString AppItem::groupId(const GroupKind kind) const
{
    return m_groupIds.value(kind,"");
}

AppItem::GroupKind AppItem::groupKind() const
{
    return m_groupKind;
}

void AppItem::setStoreId(const QString &storeId)
{
    m_storeId = storeId;
}

void AppItem::setUuid(const QString &uuid)
{
    m_uuid = uuid;
}

void AppItem::setName(const QString &name)
{
    m_name = name;
}

void AppItem::setIcon(const QString &icon)
{
    m_icon = icon;
}

void AppItem::setVendor(const QString &vendor)
{
    m_vendor = vendor;
    emit vendorChanged();
}

void AppItem::setVersion(const QString &version)
{
    m_version = version;
    emit versionChanged();
}

void AppItem::setDescription(const QString &description)
{
    m_description = description;
}

void AppItem::setHearts(int hearts)
{
    if (m_hearts == hearts)
        return;
    m_hearts = hearts;
    emit heartsChanged();
}

void AppItem::setIsWatchFace(bool isWatchFace)
{
    m_isWatchFace = isWatchFace;
    emit isWatchFaceChanged();
}

void AppItem::setIsSystemApp(bool isSystemApp)
{
    m_isSystemApp = isSystemApp;
}

void AppItem::setHasSettings(bool hasSettings)
{
    m_hasSettings = hasSettings;
}

void AppItem::setAndroidCompanionUrl(const QString &url)
{
    const QUrl source(url, QUrl::StrictMode);
    const bool playStore = (source.scheme() == QStringLiteral("https") || source.scheme() == QStringLiteral("http"))
        && source.host() == QStringLiteral("play.google.com") && source.path() == QStringLiteral("/store/apps/details");
    const bool market = source.scheme() == QStringLiteral("market")
        && source.host() == QStringLiteral("details") && source.path().isEmpty();
    QString marketUrl;
    if (source.isValid() && (playStore || market)) {
        const QString package = QUrlQuery(source).queryItemValue(QStringLiteral("id"), QUrl::FullyDecoded);
        static const QRegularExpression packageName(QStringLiteral("\\A[A-Za-z][A-Za-z0-9_]*(?:\\.[A-Za-z][A-Za-z0-9_]*)+\\z"));
        if (packageName.match(package).hasMatch())
            marketUrl = QStringLiteral("market://details?id=") + package;
    }
    if (m_androidCompanionMarketUrl != marketUrl) {
        m_androidCompanionMarketUrl = marketUrl;
        emit androidCompanionMarketUrlChanged();
    }
}

void AppItem::setCompanion(bool companion)
{
    if (m_companion != companion) {
        m_companion = companion;
        emit companionChanged();
    }
}

void AppItem::setCompanionRequirement(bool hasCompanion, CompanionRequirement requirement)
{
    if (m_companion == hasCompanion && m_companionRequirement == requirement)
        return;
    m_companion = hasCompanion;
    m_companionRequirement = requirement;
    emit companionChanged();
}

void AppItem::setCategory(const QString &category)
{
    m_category = category;
}

void AppItem::setCollection(const QString &collection)
{
    m_collection = collection;
}

void AppItem::setScreenshotImages(const QStringList &screenshotImages)
{
    m_screenshotImages = screenshotImages;
}

void AppItem::setHeaderImage(const QString &headerImage)
{
    m_headerImage = headerImage;
    emit headerImageChanged();
}

void AppItem::setGroupId(const QString &groupId, const GroupKind kind)
{
    m_groupIds[kind]=groupId;
    emit groupIdChanged();
}

void AppItem::setGroupKind(const GroupKind kind) {
    m_groupKind = kind;
    emit groupKindChanged();
    emit groupIdChanged();
}

QString AppItem::headerImage() const
{
    return m_headerImage;
}

QVariantList AppItem::changeLog() const
{
    return m_changeLog;
}

QString AppItem::sourceForStoreId(const QString &id)
{
    static const QRegularExpression scopedId(QStringLiteral("\\A(core:)?[0-9a-fA-F]{24}\\z"));
    const auto match = scopedId.match(id);
    if (!match.hasMatch())
        return QString();
    return match.captured(1).isEmpty() ? QStringLiteral("rebble") : QStringLiteral("core");
}

QString AppItem::storeSource() const
{
    return sourceForStoreId(m_storeId);
}

QString AppItem::updateStoreSource() const
{
    return sourceForStoreId(m_updateStoreId);
}

void AppItem::setUpdateCandidate(const QString &id, const QString &version, bool switchAvailable)
{
    m_updateStoreId = id;
    m_switchAvailable = switchAvailable;
    setLatest(version);
}

QString AppItem::latest() const
{
    return m_latest;
}
void AppItem::setLatest(const QString version)
{
    m_latest = version;
    emit latestChanged();
}

QVariantMap AppItem::compatibility() const
{
    return m_compatibility;
}
void AppItem::setCompatibility(const QVariantMap &map)
{
    m_compatibility = map;
    emit compatibilityChanged();
}
void AppItem::setChangeLog(const QVariantList &log)
{
    m_changeLog = log;
    emit changeLogChanged();
}
