# Folder => the targets that compile every Swift file under it. The iOS
# folders are the ones add-ios-sources.rb fills in; check-project.rb checks
# them all.
IOS_FOLDERS = {
  'Ownwave' => ['Ownwave'],
  'Surfaces' => ['Ownwave', 'OwnwaveWidgets'],
  'OwnwaveWidgets' => ['OwnwaveWidgets'],
}.freeze

FOLDERS = IOS_FOLDERS.merge(
  'Shared' => ['Ownwave', 'Ownwave Watch App', 'Ownwave EngineTests'],
  'Ownwave Watch App' => ['Ownwave Watch App'],
  # Both test targets run the same tests, so their counts stay equal.
  'Ownwave Watch AppTests' => ['Ownwave Watch AppTests', 'Ownwave EngineTests'],
).freeze
