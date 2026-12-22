#!/usr/bin/env bash
# Boots an iOS simulator, on CI with its unused services off. Sourced by the
# smoke and view-test scripts.
#
# Usage: boot_simulator <udid>
# Env:   SIMULATOR_SLIM  1 to slim a simulator outside CI too. Slimming
#                        persists on that simulator until it is erased.
#
# Why: on the `xcode-27` runner (3 cores, 7 GB), a booted iOS 27 simulator
# starts every widget extension and the Siri, Spotlight, iCloud, Health and
# Photos services. Probed on 2026-12-21, load reached 300-785 with ~240
# simulator processes, the runner's own process starved, and the job hung with
# its log lost (branch `ci/ios-hang-probe`). The tests use none of these
# services.
#
# How: launchd_sim keeps a simulator's `launchctl disable` overrides in
# /private/var/tmp/com.apple.CoreSimulator.SimDevice.<udid>/disabled.plist and
# honours them at boot (iOS 18.5 on), so a simulator seeded while shut down
# boots with these services never started. The path is undocumented, so after
# boot the services are checked and any still running is stopped.

# simslim's default profile (https://github.com/MobAI-App/simslim, v0.9.0,
# MIT) with its `store` and `web` categories kept on, so push, StoreKit and
# universal links still work. Like simslim, it leaves on services that wedge a
# simulator when disabled (routined, biomed, biomesyncd, nanoprefsyncd.2),
# gamed (XCUITest launches stall without it) and assistantd (Spotlight leaks
# memory without it). Labels a runtime does not have are ignored.
simulator_slim_services=(
  # Widgets and wallpaper. chronod starts every widget extension; without navd
  # the Maps widget stops retrying in a loop.
  com.apple.PosterBoard
  com.apple.chronod
  com.apple.liveactivitiesd
  com.apple.navd
  # Siri, Apple Intelligence, speech and on-device models.
  com.apple.assistant_cdmd
  com.apple.assistant_service
  com.apple.corespeechd
  com.apple.generativeexperiencesd
  com.apple.intelligencecontextd
  com.apple.intelligenceflowd
  com.apple.intelligenceplatformd
  com.apple.intelligencetasksd
  com.apple.knowledgeconstructiond
  com.apple.mlhostd
  com.apple.mlruntimed
  com.apple.modelcatalogd
  com.apple.modelmanagerd
  com.apple.naturallanguaged
  com.apple.parsec-fbf
  com.apple.parsecd
  com.apple.proactiveeventtrackerd
  com.apple.siri.acousticsignature
  com.apple.siri.context.service
  com.apple.siriactionsd
  com.apple.siriinferenced
  com.apple.siriknowledged
  com.apple.sirittsd
  com.apple.speechmodeltrainingd
  com.apple.suggestd
  com.apple.textunderstandingd
  com.apple.voicebankingd
  com.apple.voiced
  # Spotlight and search.
  com.apple.corespotlightservice
  com.apple.searchd
  com.apple.searchtoold
  com.apple.spotlightknowledged
  com.apple.spotlightknowledged.updater
  # iCloud and Apple Account.
  com.apple.SecureBackupDaemon
  com.apple.TrustedPeersHelper
  com.apple.akd
  com.apple.appleaccountd
  com.apple.appleaccounttransparencyd
  com.apple.appleidsetupd
  com.apple.bird
  com.apple.cdpd
  com.apple.ckdiscretionaryd
  com.apple.cloudd
  com.apple.cloudphotod
  com.apple.cloudsettingssyncagent
  com.apple.communicationtrustd
  com.apple.icloudmailagent
  com.apple.icloudsubscriptionoptimizerd
  com.apple.protectedcloudstorage.protectedcloudkeysyncing
  com.apple.sosd
  com.apple.syncdefaultsd
  # Mail, Calendar and Contacts.
  com.apple.calaccessd
  com.apple.contacts.postersyncd
  com.apple.contactsd
  com.apple.dataaccess.dataaccessd
  com.apple.email.maild
  com.apple.exchangesyncd
  com.apple.peopled
  com.apple.remindd
  # Family and Screen Time.
  com.apple.FamilyControlsAgent
  com.apple.ScreenTimeAgent
  com.apple.ScreenTimeSettingsAgent
  com.apple.UsageTrackingAgent
  com.apple.askpermissiond
  com.apple.asktod
  com.apple.familycircled
  com.apple.familynotification
  # Health, Home and Fitness.
  com.apple.activityawardsd
  com.apple.activitysharingd
  com.apple.finhealthd
  com.apple.fitcore
  com.apple.fitcore.session
  com.apple.fitnesscoachingd
  com.apple.fitnessintelligenced
  com.apple.healthappd
  com.apple.healthcontentd
  com.apple.healthd
  com.apple.healtheventsd
  com.apple.healthrecordsd
  com.apple.homed
  com.apple.homeeventsd
  # Photos and media analysis.
  com.apple.assetsd
  com.apple.assetsd.nebulad
  com.apple.mediaanalysisd
  com.apple.mediaanalysisd.service
  com.apple.medialibraryd
  com.apple.mediastream.mstreamd
  com.apple.photoanalysisd
  com.apple.photosface
  # News, Weather, Maps and games.
  com.apple.GameController.gamecontrollerd
  com.apple.MapKit.SnapshotService
  com.apple.Maps.geocorrectiond
  com.apple.Maps.mapspushd
  com.apple.Maps.mapssyncd
  com.apple.gamesaved
  com.apple.jetpackassetd
  com.apple.maps.destinationd
  com.apple.newsd
  com.apple.tipsd
  com.apple.weatherd
  # Messaging and FaceTime.
  com.apple.facetimemessagestored
  com.apple.identityservicesd
  com.apple.ids_simd
  com.apple.imautomatichistorydeletionagent
  com.apple.imcore.imtransferagent
  com.apple.imdpersistence.IMDPersistenceAgent
  com.apple.telephonyutilities.callservicesd
  # Sharing and device connectivity.
  com.apple.announced
  com.apple.avatarsd
  com.apple.carkitd
  com.apple.companiond
  com.apple.findmy.findmylocated
  com.apple.rapportd
  com.apple.sociallayerd
  com.apple.stickersd
  com.apple.tvremoted
  com.apple.wcd
  # Ads, diagnostics and telemetry.
  com.apple.ap.adprivacyd
  com.apple.ap.promotedcontentd
  com.apple.devicecheckd
  com.apple.diagnosticextensionsd
  com.apple.feedbackd
  com.apple.followupd
  com.apple.geoanalyticsd
  com.apple.purplebuddy.budd
  com.apple.rtcreportingd
  com.apple.securityuploadd
  com.apple.triald
  # Other background services.
  com.apple.StatusKitAgent
  com.apple.businessservicesd
  com.apple.coreidvd
  com.apple.countryd
  com.apple.deviceaccessd
  com.apple.ind
  com.apple.linkd
  com.apple.managedconfiguration.passcodenagd
  com.apple.merchantd
  com.apple.mobileassetd
  com.apple.replicatord
  com.apple.storagedatad
)

# The loudest log subsystems at idle; nothing here reads them. The simulator
# rejects a system-wide log level but accepts one per subsystem.
simulator_quiet_log_subsystems=(
  com.apple.locationd.Position
  com.apple.locationd.Utility
  com.apple.network
  com.apple.CFNetwork
  com.apple.icloudMCCKit
)

simulator_should_slim() {
  [[ "${SIMULATOR_SLIM:-}" == 1 || "${CI:-}" == true ]]
}

# Marks every slim service disabled in a shut-down simulator's overrides and
# keeps the entries already there. Written whole and moved into place, so
# launchd_sim never reads half a file.
simulator_seed_slim() {
  local udid="$1"
  local dir="/private/var/tmp/com.apple.CoreSimulator.SimDevice.${udid}"
  local plist="${dir}/disabled.plist" tmp commands=() label
  mkdir -p "${dir}"
  tmp="$(mktemp "${dir}/disabled.plist.XXXXXX")"
  if [[ -f "${plist}" ]]; then
    cp "${plist}" "${tmp}"
  else
    rm -f "${tmp}" # PlistBuddy creates an XML plist when the file is missing.
  fi
  # Delete then Add sets an existing entry; PlistBuddy reports the Delete of
  # a missing one and goes on, so its exit status is not checked.
  for label in "${simulator_slim_services[@]}"; do
    commands+=(-c "Delete :${label}" -c "Add :${label} bool true")
  done
  /usr/libexec/PlistBuddy "${commands[@]}" "${tmp}" > /dev/null 2>&1 || true
  plutil -lint -s "${tmp}"
  chmod 644 "${tmp}"
  mv -f "${tmp}" "${plist}"
}

# Stops any slim service still running in a booted simulator (one seeded too
# late, or booted outside this script) and quiets the log subsystems. Both
# hold until the simulator shuts down; the disable persists.
simulator_finish_slim() {
  local udid="$1" running label stopped=0
  # `launchctl list` prints PID, status, label; a loaded service that is not
  # running has PID "-".
  running="$(xcrun simctl spawn "${udid}" launchctl list 2> /dev/null | awk '$1 ~ /^[0-9]+$/ { print $3 }')"
  for label in "${simulator_slim_services[@]}"; do
    if grep -qxF "${label}" <<< "${running}"; then
      xcrun simctl spawn "${udid}" launchctl disable "system/${label}" 2> /dev/null || true
      xcrun simctl spawn "${udid}" launchctl bootout "system/${label}" 2> /dev/null || true
      stopped=$((stopped + 1))
    fi
  done
  for label in "${simulator_quiet_log_subsystems[@]}"; do
    xcrun simctl spawn "${udid}" log config --subsystem "${label}" \
      --mode level:off,persist:off 2> /dev/null || true
  done
  echo "simulator ${udid}: ${#simulator_slim_services[@]} services slimmed, ${stopped} of them were running"
}

boot_simulator() {
  local udid="$1"
  if simulator_should_slim && xcrun simctl list devices | grep -F "(${udid})" | grep -qF '(Shutdown)'; then
    simulator_seed_slim "${udid}"
  fi
  xcrun simctl boot "${udid}" 2> /dev/null || true # already booted
  xcrun simctl bootstatus "${udid}" -b > /dev/null
  if simulator_should_slim; then
    simulator_finish_slim "${udid}"
  fi
}
