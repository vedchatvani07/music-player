// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'settings_dao.dart';

// ignore_for_file: type=lint
mixin _$SettingsDaoMixin on DatabaseAccessor<AppDatabase> {
  $AppSettingsTable get appSettings => attachedDatabase.appSettings;
  $SponsorBlockCacheTable get sponsorBlockCache =>
      attachedDatabase.sponsorBlockCache;
  SettingsDaoManager get managers => SettingsDaoManager(this);
}

class SettingsDaoManager {
  final _$SettingsDaoMixin _db;
  SettingsDaoManager(this._db);
  $$AppSettingsTableTableManager get appSettings =>
      $$AppSettingsTableTableManager(_db.attachedDatabase, _db.appSettings);
  $$SponsorBlockCacheTableTableManager get sponsorBlockCache =>
      $$SponsorBlockCacheTableTableManager(
        _db.attachedDatabase,
        _db.sponsorBlockCache,
      );
}
