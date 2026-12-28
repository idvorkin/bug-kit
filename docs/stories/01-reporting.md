# Reporting a problem

Part of the [BugKit stories](README.md).

---

### User Story 001:

- **Summary:** Report a problem in five seconds with the evidence attached
- **From:** EA story 022; CG story 142; MM story 040
- **Status:** `BugReporter`, `BugReportSheet` and `BugReportWriter`.
  - The writer is verified on the host by `writerSavesTheScreenshotTheExtraFilesTheLineAndTellsTheLogger`.
  - The sheet is verified by typecheck.
  - The dialog on a device waits for the first app to migrate.
  - bug-pqh5: a report that could not be saved keeps its dialog and words, and is not called logged. Verified on the
    host by `ReportSavingFlowTests`, `aReportBugsJsonlDidNotTakeIsNotUploadedWhenItsNoteIsKept` and
    `anAutomaticReportBugsJsonlDidNotTakeIsStillUploaded`, and in the simulator by
    `aReportThatWasNotSavedKeepsItsWordsInTheDialogUntilItIs`. Not yet seen on a device with full storage.
  - bug-ewd0: `BugReportWriter.saveChecked` tells an app's own sheet whether the report was saved and what it lacks.
    Verified on the host by `anAppsOwnSheetIsToldWhenTheReportWasNotSavedAndWhenItIs`,
    `anAppsOwnSheetIsToldWhatASavedReportLacks` and `aReportWithNoFolderIsSavedWithoutItsFiles`. No app uses it yet.
- **Issues:** bug-pqh5, bug-ewd0

#### Use Case:
- **As someone** who just saw the app do something wrong
- **I want to** shake the device, type one line and move on
- **so that** the developer gets the screen, the build and the session log without my explaining

#### Acceptance Criteria:
- **Scenario:** A shake
- **Given:** the app is open on any screen
- **When:** I shake the device, type "counted 1 rep, there were 13" and tap *Log it*
- **Then:**
  - the report is stored as one line in `Documents/bugs.jsonl`, with my note, a picture of the screen as it was at the shake, the screen's name, the build and commit, and the session log's path with the moment in it;
  - the session log has `bug_report_open` and `bug_report`;
  - the app can show "Problem logged. Thanks."

- **Scenario:** The report can't be saved (the device's storage is full, say)
- **Given:** the dialog is open with my note
- **When:** I tap *Log it* or *Log it and another*
- **Then:**
  - the dialog stays open with my words and the picture, and says the report could not be saved;
  - *Copy note* beside that message copies my words as they are now, and *Copy error* copies the error without them;
  - the app's status line says "The report was not saved", never that it was logged;
  - nothing is uploaded for it, so when I tap *Log it* again and it saves, it is filed once (an automatic report, which
    nobody can log again, is still handed to the upload);
  - while a save is under way the dialog says "Saving…", a second tap does nothing and the picture can't be removed;
    Cancel still closes it.

- **Scenario:** The report can't be saved, in an app with a report sheet of its own (bug-ewd0)
- **Given:** the app saves my note through BugKit's writer
- **When:** the report can't be saved, or is saved without its picture or files
- **Then:** the app is told which, with the reason, so it can keep my note and say so; a report that was not saved is not
  uploaded, and logging the note again files it once

- **Scenario:** Changing my mind
- **Given:** the dialog is open with a note typed
- **When:** I tap *Cancel*, press Escape, or swipe the sheet down
- **Then:** nothing is saved, the log has `bug_report_cancel`, and nothing else in the app changed

---

### User Story 002:

- **Summary:** The report opens over whatever is on screen, sheets included
- **From:** EA #41; CG #182 (story 142, "A shake over a dialog")
- **Status:**
  - `BugReporter.open` captures a window, then presents from `BugReporter.topmost`: a shake uses the shaken
    window, a "report another" reopen uses the window of the dialog it just dismissed, and anything else uses
    the key window: of the scene `BugReportButton` or ⌘I belongs to, else of the active scene on screen. Which window
    is picked is verified on the host by `ReportWindowTests`. In an app with two windows on an iPad
    simulator, a report from `BugReportButton` and one that names no window opened in the window in front on every try,
    where before some opened in the background. ⌘I with several windows is still to verify on an iPad with a keyboard.
  - CG's `ShakeOverSheetUITests` covers the same design in CG.
  - iOS's shake is heard at `UIWindow`, so it reaches BugKit whatever holds first responder (#62). The
    simulator's `ShakeTests` cover a sheet, a focused text field in a sheet and an alert
    (`shakeOverASheetOpensTheReportOverThatSheet`, `shakeInAFocusedTextFieldInsideASheetOpensTheReport`,
    `shakeOverAnAlertOpensTheReport`), the report opens over the shaken window rather than the key one
    (`theReportOpensOverTheWindowThatWasShakenNotTheKeyOne`), and a shake in another scene's window leaves this
    scene alone (`aShakeInAnotherScenesWindowLeavesThisSceneAlone`); a physical shake on a device is still to do.

#### Use Case:
- **As someone** reporting a problem with a settings sheet or a list open
- **I want to** have the report open on top of it and the sheet still there afterwards
- **so that** reporting never loses my place, and the picture shows what I was looking at

#### Acceptance Criteria:
- **Scenario:** A shake over a sheet
- **Given:** a sheet is up (settings, a list, a naming card)
- **When:** I shake, then cancel; and shake again
- **Then:**
  - the report opens over the sheet each time, and its picture shows the sheet;
  - after *Cancel* or *Log it* the sheet is still there;
  - `bug_report_open` says what it opened `over`.

- **Scenario:** Several windows
- **Given:** the app has several windows open, some in the background
- **When:** I report a problem with a button or ⌘I
- **Then:**
  - the report opens in the window I used, and its picture shows that window;
  - when the app opens the report without saying which window, it opens in the active one on screen, never in one in
    the background while another is on screen. With two side by side that can be either.

- **Scenario:** A second shake while typing
- **Given:** the dialog is open with half a note typed
- **When:** the device is shaken again
- **Then:** the note is kept, and the log says `already_open` (`aSecondShakeWhileTypingKeepsTheNote`, host)

- **Scenario:** The dialog went away without a cancel (BugKit #96, CG #425)
- **Given:** a report was open and the phone locked, so the dialog is gone but was never cancelled or saved
- **When:** I shake or press Report a problem
- **Then:** a fresh report opens, and the log says `bug_report_cancel` with `stale: true` first (`aReportWhoseDialogIsGoneDoesNotBlockTheNext`, host; `aReportSheetDismissedBehindBugKitsBackDoesNotBlockTheNext`, simulator; the lock itself to verify on the phone)

---

### User Story 003:

- **Summary:** Several problems in a row: "Log it and another"
- **From:** EA #212 (story 022); MM story 061 (mmn-2jn); CG story 142, a85e228
- **Status:**
  - `BugReportFlow.log(another:style:)`, verified on the host by `logItAndAnotherSavesThenOpensAFreshReport` and `recaptureClosesThenReopensAFreshReport`.
  - `.recapture` waits for the closed dialog to leave before capturing (BugKit #107, CG #740), verified on the simulator by `anotherWaitsForTheClosedDialogToLeave`; Mac Catalyst itself is still to verify on the Mac.
  - Unique folders within one second are verified by `folderNamesAreUniqueWithinOneSecond`.
  - Two saves at once are verified by `sixtyFourConcurrentAppendsGiveSixtyFourValidLines`.
  - Still dictating into the next report (#121, CG #341): `BugReportFlow`'s carried dictation, verified on the host by `anotherWhileDictatingDictatesTheNextReport`, `anotherWhileTypingLeavesTheMicOff` and `recaptureCarriesTheMicToTheReopenedReport`; the sheet restarting the mic is verified by typecheck, and a real voice across two reports is a phone check still to do.

#### Use Case:
- **As someone** who noticed several things wrong at once
- **I want to** save a report and be straight back in an empty one
- **so that** I file each bug on its own, without shaking again for each

#### Acceptance Criteria:
- **Scenario:** Keep the moment (`another: .keepMoment`, the default)
- **Given:** a report has a note typed
- **When:** I tap *Log it and another*, type a second note and tap *Log it*
- **Then:**
  - two reports are stored, each with its own note, both with the shake's picture;
  - the dialog stayed up between them, and its note field was empty and focused.

- **Scenario:** A fresh picture each time (`another: .recapture`)
- **Given:** the app chose `.recapture`
- **When:** I tap *Log it and another*
- **Then:**
  - the dialog closes;
  - once it is off screen, the screen underneath is captured again;
  - a fresh, empty dialog opens with `source` "another".

- **Scenario:** Still dictating (#121, CG #341)
- **Given:** I am speaking the note, the microphone recording
- **When:** I tap *Log it and another* (or press ⇧⌘Return)
- **Then:**
  - my last words are kept and the report is saved with them, as now;
  - the fresh, empty report starts listening again by itself, in either style, so I go on speaking the next problem;
  - had I been typing, not dictating, the fresh report opens with the microphone off, as before;
  - *Log it*, Cancel and a swipe down never start the microphone again;
  - if it can't start again (the app holds the microphone, a permission was withdrawn), the dictation problem shows as for a tap, and I can still type.

- **Scenario:** Two in one second
- **Given:** two reports are saved within the same second
- **Then:**
  - they get folders `<stamp>` and `<stamp>-2`;
  - `bugs.jsonl` has both lines, neither overwriting the other (MM mmn-cfr).

---

### User Story 004:

- **Summary:** A gentle shake opens the report, not only a hard one
- **From:** CG story 146 (#164)
- **Status:**
  - `ShakeGesture` (host: `aQuickLightShakeIsAShake`, `onePushIsNotAShake`, `aSlowSwayAndAWeakJiggleAreNotShakes`, `oneShakeOpensOneSheet`).
  - `ShakeMotion`, behind `options.gentleShake` (on by default), verified by typecheck.
  - The threshold on a device was not checked in BugKit. CG has not checked it on a phone either.

#### Use Case:
- **As** the person reporting problems many times a day
- **I want to** open the report with a quick, gentle shake
- **so that** reporting stays a reflex, not a workout

#### Acceptance Criteria:
- **Scenario:** A quick back-and-forth
- **Given:** the app is open and in front
- **When:** I give the device three quick, light flicks (about 1.8 g) that iOS's own shake ignores
- **Then:**
  - the report opens once;
  - the log has `shake` with source motion and `peak_g`;
  - walking with the device, or setting it down on a bench, opens nothing.

---

### User Story 005:

- **Summary:** A button, and ⌘I on a keyboard, for when shaking is awkward
- **From:** MM story 040 (⌘I), MM story 09 (iPad: Settings → Report a bug); EA's "Report a problem" on the start panel; CG Diagnostics
- **Status:**
  - `BugReportButton` and `options.commandI`, verified by typecheck.
  - `shakeEnabled = false` silences shakes during instrumented runs (EA story 037).

#### Use Case:
- **As someone** with the iPad on a stand, or typing on a keyboard
- **I want to** open the report with a button or ⌘I
- **so that** I can report without picking the device up

#### Acceptance Criteria:
- **Scenario:** ⌘I on the iPad
- **Given:** a hardware keyboard is attached
- **When:** I press ⌘I
- **Then:** the report opens as a shake would, and `bug_report_open` has source `key`

---

### User Story 006:

- **Summary:** Keys inside the dialog
- **From:** MM story 040 ("press Return"), story 061 (⌘Return for Save and Another)
- **Status:** `options.dialogKeys`, verified by typecheck.
  - In BugKit, ⌘Return is *Log it* and ⇧⌘Return is *Log it and another*.
  - This differs from MM, where Return saves and ⌘Return saves another. BugKit's note field is multi-line, so Return types a new line.

#### Use Case:
- **As someone** reporting from a keyboard
- **I want to** save, save-and-another and cancel without the mouse or a tap
- **so that** reporting does not interrupt my hands

#### Acceptance Criteria:
- **Scenario:** Keyboard only
- **Given:** the dialog is open with a note
- **When:** I press ⌘Return / ⇧⌘Return / Escape
- **Then:** the report is logged / logged with a fresh one opened / cancelled

---

### User Story 007:

- **Summary:** Speak the note
- **From:** CG #239 (story 142, "Speaking the note")
- **Issues:** #7, #1 (voice-input clarification), #113 (a transcript doubled with no space), #128 (dictation on an
  AirPods HFP input stopped about 150 ms after it started; CG #1090, CG beads ofed and uwn1), #133 (log why the
  microphone changed), #139 (the input coming back to the picked microphone stopped dictation; CG #1264); beads
  bug-9j5, bug-ig8, bug-14f, bug-akc; CG #1592 (a dictation stopped "interrupted" seconds after the app
  came back to the front, with no reason logged); bug-vxw (#142: a device change settles with one rebuild, as
  CG's call does since its #1698); bug-gpw (a rebuild took the microphone while the app held it); bug-tk1 (a stop put dictation's session back over
  the app's call); bug-7pv (a dictation resumed as the last one ended got the old one's finish back from Log it, and
  never stopped or handed the floor back); bug-gabe (words the speech service had already sent were dropped when the
  dictation failed just after them)
- **Status:**
  - `NoteDictation`, behind `options.dictation` (off by default: it needs the speech and microphone usage strings). Verified by typecheck.
  - `DictationText.merge` is verified on the host by `dictatedWordsGoAfterTheTypedNote`.
  - A transcript that is its phrase twice with nothing between is kept once (#113, CG #822), verified on the host by
    `dictationATranscriptThatIsItsPhraseTwiceIsKeptOnce`; speech that really repeats stays, by
    `dictationSpeechThatRepeatsIsKeptAsSpoken`.
  - The permission prompts and music carrying on are device checks, still to do.
  - An engine configuration change while dictating (#128, PR #135, c6906ac, v0.3.17; #142 makes it follow the route
    whenever it changes): every one is logged as `dictation_engine_config`; the rebuild on the input as it is now,
    early or late, and the `engine_config` failure after three rebuilds in ten seconds, are decided by
    `DictationRules.engineChange` and `recentRebuilds`, verified on the host by
    `aStoppedEngineIsRebuiltOnTheNewInputWheneverItChanges` and `onlyRecentRebuildsCountTowardTheLimit`; a route
    change never stops dictation, decided by `DictationRules.routeChange` and verified by
    `aRouteChangeFollowsTheNewInput`; the capture compiles for iOS (the CI adoption step, run on the Mac); the copied state and its own `where` by `dictationEngineChangeFailureCarriesWhatChanged` (Mac host). The capture itself is verified by
    typecheck. Dictation carrying on after AirPods take the input at start is an iPad/iPhone check with AirPods,
    still to do.
  - A device change settling with one rebuild (bug-vxw, CG #1698's rule): the own-change window, the one recheck,
    `settling` while a rebuild or recheck is pending, the first change after a start still rebuilt at once, and the
    flapping limit counting only real changes are decided by `DictationSettling`, verified on the host by
    `theFirstChangeAfterAStartIsRebuiltAtOnce`, `aRebuildsOwnChangeIsRecheckedOnceAndNotCounted`,
    `aStoppedEngineGetsOneRecoveryOnTheSameInput`, `aNewInputAtTheReadyPollCountsAndRenewsSameInputRecovery`,
    `aMissingInputDoesNotSpendAFlappingSlot`, `aDifferentInputAtTheReadyPollRespectsTheFlappingLimit`,
    `aChangeWhileARebuildWaitsForItsMicrophoneIsSettling` and
    `realChangesPastTheWindowStillHitTheFlappingLimit`; the 2-second microphone wait by `DictationRules.micReady`,
    verified by `aMicrophoneWithNoFormatYetIsWaitedForUpToTwoSeconds`. The capture's wait, recheck and stop guard
    compile for iOS and as an app extension (Mac, Swift 6); AirPods to a USB microphone mid-dictation is a device
    check, still to do.
  - How long each audio call took (#137, bug-11qz): the fields by `DictationLaps`, verified on the host by
    `eachAudioCallIsLoggedInMillisecondsUnderItsOwnName` and `theFirstAudioIsCountedOnceFromTheRunningEngine`; both
    events carrying them by `dictationLogsHowLongEachAudioCallTook`, and only the dictation's own by
    `aDictationThatNeverOpenedTheMicrophoneLogsNoAudioTimes`; `ms_first_audio` left out, not null, when audio came
    but its time can't be read by `audioNotYetHandledIsNotLoggedAsNone`. The capture timing its calls is verified only by
    compiling for iOS and as an app extension; the numbers are a device check, still to do.
  - The audio calls off the main thread (#137, bug-11qz), verified on the host with a capture that blocks: the main
    thread free while the microphone opens and closes (`openingAndClosingTheMicrophoneLeaveTheMainThreadFree`,
    `aFinishWhileTheMicrophoneOpensNeverHoldsTheMainThread`); a stop or an app's call during the opening or a late restore
    (`aStopWhileTheMicrophoneOpensLeavesNoneOpen`, `anAppThatTakesTheMicrophoneWhileItOpensKeepsItsSession`,
    `aStopWaitsForARestoreStillUnderWay`); the 3-second limit (`aStopGivesUpOnAnAudioCallThatNeverReturns`,
    `aRestoreThatFinishesAfterTheStopGaveUpTouchesNothing`, `anAppsObserverOnTheMainQueueCannotHangAStop`); an
    app that drops it without waiting (`abandoningAnOpeningThatHangsWaitsForNothing`,
    `abandoningAClosingThatHangsKeepsTheWordsAndTheCallsSession`); no opening step once the turn ended while the app
    was being asked (`anAnswerThatComesAfterTheEndOpensNothing`), nor the engine started
    when it ended during the engine's preparing (`anEngineStillPreparingAtTheEndIsNeverStarted`); the microphone listing under the same rules
    (`aRefreshPutsTheSessionBack`, `aListingThatComesBackAfterAnAbandonTouchesNothing`,
    `aListingThatGetsItsTurnAfterAnAbandonTouchesNothing`, `aListingLeavesTheSessionToAnAppThatTookTheMicrophone`);
    a `finish` while the microphone closes (`aFinishDuringTheClosingSaysWhetherTheWordsAreIn`); a silent dictation
    dropped after the notice (`aDictationDroppedAfterTheNoSoundNoticeEndsAtOnce`); quick
    stops and starts (`stoppingAndStartingQuicklyEndsInOneOpenMicrophone`); listening only from the first audio, the
    notice and the failed start (`listeningIsSaidOnlyOnceAudioArrives`,
    `everythingHeardWhileTheScreenStillSaidStartingIsSent`, `aSilentMicrophoneIsSaidThenEndsAsAFailedStart`,
    `soundAfterTheNoticeIsSimplyListening`, `anOpeningThatNeverReturnsAlsoEndsAsAFailedStart`); the tap that stops a start
    (`aTapWhileStartingStopsIt`); "starting" on screen first (`theScreenShowsStartingBeforeTheMicrophoneOpens`). The
    capture and the dialog compile for iOS and as an app extension; a real Bluetooth route is a device check, still to
    do.
  - A rebuild giving way when the app holds the microphone (bug-gpw): decided by `DictationRules.recovery`, verified
    on the host by `aRebuildGivesWayWhenTheAppHoldsTheMicrophone`; the stop's message and copied state (`where:
    mic_busy`, `action: host_busy`, `mic_wait_ms`, `restore_skipped`, the engine change's fields kept) by
    `DictationRules.hostBusyStop`, verified by `aRebuildThatGaveWayStopsWithTheInUseMessageAndTheEngineChangeFields`;
    `NoteDictation` handing the capture the app's live check, and that stop shown as a copyable problem with the note
    kept, by `dictationRecoveryAsksTheHostAndStopsWhenItHoldsTheMicrophone` (Mac host). The capture calling them, with
    its one restore leaving the app's session alone (bug-tk1, below), is verified only by compiling for iOS and as an
    app extension; a call starting while dictation waits for its microphone is a device check, still to do.
  - Every stop leaving the session to the app that holds the microphone (bug-tk1): decided by
    `DictationRules.restoresSession`, verified on the host by
    `aStopRestoresTheSessionOnlyWhenTheAppDoesNotHoldTheMicrophone`; the capture asking it in its one restore compiles
    for iOS and as an app extension; a stop during the app's call on a device is still to do.
  - Asking never takes the microphone; only starting does (bug-0pg): the optional `acquireMicrophone` hook, asked
    once per dictation just before the microphone opens, is verified on the Mac host by
    `dictationTakesTheMicrophoneOnceJustBeforeOpeningItAndLooksOtherwise` (not by a refresh or the stop),
    `dictationRefusedAtTheTakeDoesNotOpenTheMicrophone` and `dictationRefusedAtTheTakeCopiesNoStaleCaptureState`;
    a rebuild's check not taking it is not yet verified on the host. Apps without the hook compile unchanged (the
    adoption fixtures). Its use in an app is that app's check.
  - A dictation dropped while busy (bug-28f): its owner going away mid-dictation, with no `stop`, still stops
    capture, puts the session back, cancels the provider, logs `dictation_stop` (`why: deinit`) and hands a taken
    floor back once. Verified on the Mac host by
    `aDictationDroppedWhileListeningPutsTheSessionBackAndHandsTheFloorBackOnce`; the guide's sample now stops on
    disappear. A device has not checked it.
  - Handing the microphone back (bug-9s9): the optional `releaseMicrophone` hook, called once when a dictation that
    took the floor ends, after the session is put back and dictation is no longer busy, is verified on the Mac host by
    `aTakenFloorIsHandedBackOnceWhenTheDictationFinishes` (and not again by a later stop),
    `aTakenFloorIsHandedBackOnceOnStopAndOnInputLost`, `aTakenFloorIsHandedBackWhenTheMicrophoneFailsToOpen` (also
    after a saved microphone fell back to Automatic), `aTakenFloorIsHandedBackOnceWhenTheFinishFails`,
    `aFloorNeverTakenIsNeverHandedBack` (a refused take, a failure before the take),
    `aFloorTakenByAnotherAppIsHandedBackAndTakenAgainOnResume`, `aReleaseHookThatStopsAgainDoesNotHandBackTwice` and
    `anAppThatTakesButPassesNoReleaseStillDictates`. A dictation resumed in the moment the last one ends (bug-7pv,
    the CI flake of the resume test) stops and hands its own floor back on Log it, verified on the Mac host by
    `aDictationStartedAsTheLastOneEndsFinishesItsOwnWords`, which resumes from the release hook to force that moment
    every run. The hook's plumbing through `BugReporterHooks` is verified by the
    iOS typecheck; apps without it compile unchanged.
  - Words already received when a dictation fails (bug-gabe): they reach the note before it ends, for at most a second,
    verified on the Mac host with the main thread held busy by `wordsAlreadyReceivedReachTheNoteWhenDeepgramFails`,
    `wordsAlreadyReceivedReachTheNoteWhenTheStopTimesOut`, `aStuckProviderCannotHoldTheNoteOpen`,
    `theFirstFailureIsTheOneShown`, `captureLossKeepsItsProblemWhenFinishFails`,
    `recognizerFailureBeforeFinishTimeoutKeepsItsProblem`, `aStopThatReturnsAfterItTookTooLongIsStillAFailure`,
    `stoppingFromAnObserverOfTheFailureLeavesNothingBusy`,
    `aPlainStopCancelsTheProviderOnce`, `aCancelWhileTheLastWordsArriveAddsNothingToTheNextDictation`,
    `bufferedAudioIsSentOnlyDuringACleanStop` and `aCleanDrainLetsLogItProceedWhenCaptureIsLost`.
    All callers waiting for a failed stop return false by the end of the drain, including when the provider is still
    hung. A clean stop sends the remaining audio and returns true even after a microphone interruption.
    Apple's provider ends a stop the way the timed-out
    one there does; its own recognizer is a device check, still to do.
  - The input coming back to the picked microphone (#139, CG #1264): it never stops dictation, decided by
    `DictationRules.backOnPick` and `routeChange`, verified on the host by `backOnThePickNeedsAPickTheTapLeft` and
    `aRouteChangeFollowsTheNewInput`; every route change is logged as `dictation_route_change` (#133), its fields
    by `aRouteChangeCarriesWhatChanged`. The capture is verified by an iOS device-SDK build. The iPad with AirPods and
    the built-in microphone picked is a device check, still to do.
  - The host test `anInterruptionCarriesWhatTheSystemSaid` checks the JSONL fields for CG #1592.
    The log line on a real interruption is a device check, still to do.
  - Another app taking the mic (bk-983): the decision is `DictationRules.interruption`, verified on the host by
    `onlyAnotherAppTakingTheMicIsNotAFailure`; the notice, no problem and resume by
    `dictationMicTakenByAnotherAppShowsResumeAndFilesNothing`, and other causes still failing by
    `dictationOtherInterruptionStillFails`; later failures and a failed resume filing nothing, and the notice clearing,
    by the `dictationMicTaken…`, `dictationFailedResume…` and `dictationStopOrFreshReport…` tests (Mac host).
    That Wispr Flow sends reason 0 without the suspension flag is a device check, still to do.
  - The error is a `BugProblemView` with Copy error, behind `options.copyableErrors` (on), from CG's ProblemView
    (bug-kit#7). The copied text is verified on the host by `BugProblemTests`; the view by typecheck. Pasting from a
    real refusal is a device check, still to do.
  - The app's own words (bead bug-c4mh): the order, the limit of 100 and no blank ones by `DictationRules.contextualStrings`,
    verified on the host by `theWordsToListenForKeepTheirOrderUpToApplesLimit`; the list read at each start by
    `theProviderIsMadeAtEachStartSoAChangedWordListReachesTheNextDictation` (Mac host); the words on Apple's request,
    and none by default, by `AppleDictationWordsTests` (simulator); the guide's sample by the iOS typecheck
    (`DictationWordsAdoption.swift`). That a listed name is heard better is a device check, still to do.

#### Use Case:
- **As someone** with one hand on a kettlebell or a steering wheel
- **I want to** tap the microphone and say what went wrong
- **so that** a report takes no typing

#### Acceptance Criteria:
- **Scenario:** Speaking
- **Given:** the dialog is open, with or without words typed, and no call is up
- **When:** I tap the microphone, say "the timer skipped the rest", and tap it again
- **Then:**
  - the words appear after anything I had typed, once, even when the recognizer hands them over twice with no space;
  - music that was playing keeps playing;
  - the log has `dictation_start` and `dictation_stop`.

- **Scenario:** Names the recognizer doesn't know (bead bug-c4mh)
- **Given:** the app gives Apple Speech a list of words to expect
- **When:** I dictate
- **Then:**
  - the recognizer is told those words, in the app's order, at most 100 of them;
  - a word the app adds later counts from my next dictation;
  - the words are in no log, report or error;
  - an app that gives no list dictates as before.

- **Scenario:** The microphone takes long to open (#137, bead bug-11qz)
- **Given:** a Bluetooth output, with which starting can take over a second
- **When:** I tap the microphone, and later tap it again
- **Then:**
  - the app keeps moving the whole time; the dialog says "Starting voice input…" before the audio work begins, and
    "Finishing voice input…" until the microphone is closed;
  - it shows as listening only once audio really arrives, so I never speak to a microphone that isn't there yet; what it
    hears from then on is all kept;
  - with no audio 5 seconds after it began to open, the dialog says "No sound from the microphone yet" and goes on trying;
    when audio comes it is simply listening;
  - with none after 15 seconds the start has failed: "No sound came from the microphone. Your note is still here.",
    copyable, with how far it got, the audio route and how long it waited;
  - I can stop it at any of these moments by tapping the microphone again, and then no microphone stays open and no
    error shows.

- **Scenario:** A call starts while the microphone opens or closes (bead bug-11qz)
- **Given:** a tap has the microphone opening, or a stop has it closing
- **When:** the app starts a call, stopping dictation first
- **Then:**
  - once that stop is over the microphone is closed and the app's audio settings are its own again, so nothing dictation
    does later changes the call's;
  - the stop waits for the audio work under way, for at most 3 seconds, and the log says how long it waited;
  - if the audio work has not come back by then, the stop goes on without it: when it does come back, dictation opens
    nothing more and leaves the audio settings alone;
  - an app that waits in its own way first asks dictation to finish, and drops it if it is still not done: that takes no
    time at all, keeps the words so far, and dictation then leaves the audio settings alone;
  - an app that only says it is busy, without stopping dictation, keeps its audio settings too.

- **Scenario:** The microphone is busy or refused
- **Given:** a call holds the microphone (`microphoneBusy`), or speech recognition is off
- **Then:**
  - the button is off, or the dialog says why in words;
  - the log has `dictation_error` with the reason.

- **Scenario:** Dictation fails just after some words arrived (bead bug-gabe)
- **Given:** the speech service has sent words that are not in the note yet
- **When:** the stop can't be sent or times out, the sound can't be sent, or the service answers with an error
- **Then:**
  - those words are in the note when the dictation ends, and the dialog keeps the first problem and its state,
    including a microphone interruption before a failed stop. Later failures each have their own log entry;
  - sending microphone audio stops when the failure begins, and a service that never lets go holds the dictation
    at most about a second longer. All callers awaiting the failed stop return false even if the service still hangs;
  - a clean stop sends all buffered audio and allows a waiting Log it to save the completed note even after a
    microphone interruption, whose problem and log entry are kept;
  - if I cancel meanwhile, what the note shows stays as it is, and nothing late reaches it or my next dictation.

- **Scenario:** Asking who has the microphone never takes it; only starting does (bead bug-0pg)
- **Given:** the app keeps its own record of who has the microphone, and gives BugKit both a way to ask whether it is
  busy and a way to take it
- **When:** the dialog draws its microphone button, dictation checks again while it starts, reopens the microphone
  after a headset change, or stops and decides whether to hand the audio back
- **Then:**
  - each of those only asks; none of them takes the microphone, even while dictation is starting;
  - dictation takes the microphone once, just before it opens it, after a check that found it free; if the app says no there,
    dictation does not start and says the microphone is in use by this app, as a busy check would, with no audio
    state from an earlier failed start;
  - an app that also gives a way to take it back hears, once, when that dictation ends by any stop, failure, closing
    the report, or a microphone that fails to open right after the take (bead bug-9s9), after dictation has put the
    audio back and is no longer busy; a dictation the app refused, or one that failed before taking, hands nothing
    back;
  - an app that gives no way to take it back treats dictation as holding the microphone only while dictation is busy;
  - the same holds when the app's own dictation is dropped mid-dictation (its screen or model goes away and nothing
    stopped it, bead bug-28f): the audio is put back, the service is cancelled and the microphone is handed back once;
  - an app that gives no way to take the microphone works as before.

- **Scenario:** The microphone settles onto a headset as I start (#128)
- **Given:** AirPods (or another Bluetooth headset) are connected, and the picker says Automatic or the AirPods
- **When:** I tap the microphone and the audio system moves the input onto the headset, or changes its format, in the
  first moments of listening
- **Then:**
  - dictation keeps listening, on the headset, without my tapping again: the stopped microphone is rebuilt on the
    headset;
  - every change is in the log as `dictation_engine_config`: milliseconds since start, whether it was BugKit's own
    audio engine, whether the engine was still running, the sample rate and channel count before and after, the input
    and output port types, the I/O buffer duration, and what was done (`ignore`, `rebuild`, `recheck`, `settling`,
    `host_busy` or `fail`); a rebuild is followed by `dictation_engine_rebuilt` with the new rate, the input and how
    long it waited for the microphone;
  - a rebuild that fails stops dictation with "The microphone stopped. Your note is still here.", and what I typed or
    said so far stays.

- **Scenario:** The microphone changes while I'm dictating (#142, CG #1398)
- **Given:** I am dictating, a minute in or a second in
- **When:** the audio system moves the input to another microphone (the AirPods drop and a USB microphone takes over,
  or a headset connects), and the format changes with it (24 kHz mono to 48 kHz stereo, say)
- **Then:**
  - dictation keeps listening on the new microphone, without my tapping again, and the words heard so far stay;
  - a route change is never "the microphone changed"; the engine change that comes with it rebuilds the microphone on
    the new input, at its format;
  - only a route flapping, three rebuilds inside ten seconds, stops dictation with "The microphone stopped. Your note
    is still here.", the copied error carrying the engine change's fields.

- **Scenario:** A device change settles with one rebuild (#142, bead bug-vxw; CG #1698's rule)
- **Given:** I am dictating, and the input moves to another microphone (AirPods connecting, a USB microphone plugged in)
- **When:** the audio engine is rebuilt for that change
- **Then:**
  - a change in the 1.5 seconds after a rebuild starts schedules one recheck at the end of that window. If the
    engine is still stopped, the replacement checks the live input when its format is ready. A confirmed change
    from the input the last rebuild opened on counts toward the flapping limit and renews the recovery allowance.
    When the input is the same or its identity is unavailable, dictation allows one uncounted recovery rebuild per
    counted change;
  - more changes while a rebuild or a recheck is pending are logged as `settling` and start nothing;
  - if the new microphone reads no audio yet (0 Hz, the phone still switching it over), dictation waits for it, up to
    two seconds (while it has heard nothing yet, as long as a start may take: 15 seconds, bead bug-11qz), looking
    about four times a second, and listens on it if a poll finds a valid format before the
    deadline, the words so far kept;
  - if the deadline expires first, dictation stops with "The microphone stopped. Your note is still
    here.", the copied error saying it waited and found no audio format;
  - the first change after I tap the microphone (a headset settling at start, CG #1090) and a change a second in (CG
    #1398, 1065 ms) are still rebuilt at once: the 1.5-second window follows only a rebuild of BugKit's own;
  - a rebuild keeps the microphone the route is on: it does not set the session's category or input again;
  - stopping, or starting a new dictation, while it waits ends the wait: it never opens the microphone afterwards;
  - an interruption while it waits (another app taking the mic) is still handled as any interruption is.
  - a rebuild never takes the microphone while this app says it is busy (a call started while dictation waited for
    its microphone, bead bug-gpw): just before it opens the microphone again, whether at once, after the wait or
    after a recheck, it asks the app, and if the app holds the microphone dictation stops with "The microphone is in
    use by this app. Your note is still here.", the copied error saying `where: mic_busy` with the engine change's
    fields, and the log's `dictation_engine_config` action is `host_busy`; what I typed or said so far stays; and the
    app's audio session is left as the app has it: dictation does not put its own settings back or deactivate it
    (`restore_skipped: true`).
  - whatever ends dictation while this app says it holds the microphone (bead bug-tk1: the microphone never coming
    back within its two seconds, a route flapping, a rebuild that fails, my tapping Stop or closing the report during
    the app's call), the app's audio session is left as the app has it: dictation does not put its own settings back
    or deactivate it, and the log has `dictation_restore_skipped` saying why (`host_busy`); when the app does not
    hold the microphone, dictation hands the session back as before.

- **Scenario:** The headset takes the input from the microphone I picked, then gives it back (#139)
- **Given:** I picked a microphone in the picker (the built-in one, say), and AirPods are connected
- **When:** I tap the microphone, the audio system moves the input onto the AirPods as listening starts, and a few
  seconds later puts it back on the microphone I picked
- **Then:**
  - dictation keeps listening the whole time, without my tapping again: on the headset after the start rebuild above,
    then on the microphone I picked; the input coming back to my pick is never "the microphone changed", whenever it
    comes, and the engine change that comes with it rebuilds the microphone onto my pick;
  - when the input moves to a microphone I didn't pick, dictation follows it (#142) rather than stopping.

- **Scenario:** The log says why the microphone changed (#133, #139)
- **Given:** I am dictating
- **When:** the audio route changes (a headset connects or drops, the input moves, the format changes)
- **Then:**
  - the log has `dictation_route_change` with the reason the system gave, the input port types before and after, the
    input dictation started on, the one it is on now, the picked one (or none for Automatic), the milliseconds since
    start, and what was done (`keep`, `follow` or `back_on_pick`); a route change never stops dictation (#142).

- **Scenario:** The log says which audio call was slow (#137)
- **Given:** I dictate, then stop
- **When:** the microphone opens and closes
- **Then:**
  - `dictation_start` has how long each call took that opened it, and `dictation_stop` how long the first audio took to
    come, or that none came, and each call that closed it
    ([the fields](../report-format.md#how-long-dictations-audio-calls-took)).

- **Scenario:** The system interrupts the microphone (CG #1592)
- **Given:** I am dictating a note
- **When:** an audio-session interruption notification arrives, including one delivered when I return to the app
- **Then:**
  - the session log has a [dictation interruption record](../report-format.md#dictation-interruption-records)
    for that notification.
  - a began interruption stops dictation and keeps what I said and typed.

- **Scenario:** Another app takes the microphone (bk-983, CG #1592, #1593)
- **Given:** I am dictating a note
- **When:** another app takes the microphone (a dictation keyboard such as Wispr Flow, a phone call): a began
  interruption with the default reason, not one delivered after a suspension
- **Then:**
  - dictation stops and keeps what I said and typed;
  - instead of an error, one line says "Mic taken by another app, tap to resume", and tapping it dictates again;
  - no automatic report is filed (no `problem` is set, so no `BugProblemView` shows), even if the final words fail or
    resuming cannot start, which shows the line again;
  - closing the sheet or starting a fresh report clears the line;
  - every other began interruption still stops with "The microphone was interrupted", which files a report.

- **Scenario:** Copying the error
- **Given:** the dialog says why dictation failed
- **When:** I tap Copy error and paste into an issue
- **Then:**
  - the paste has the message, `context: BugReportSheet.dictation`, `build:` with the version and commit, and the
    state (`auth`, `mic`, `recognizer` or `error`, and `mic_busy`), one per line;
  - when something failed underneath (the audio session, the recognizer, the engine), the state says what: `where`
    (`start`, `audio_send` or `recognizer`), the error's own words as `error`, and its `domain` and `code` (#117);
  - when the microphone itself stopped, `where` says which: `engine_config` (the
    audio engine was reconfigured, with the same fields as its `dictation_engine_config` log line), `interruption`
    or `audio_overflow` (#128);
  - the log has `ui` with `action: copy_error` and `from: tap`.

---

### User Story 008:

- **Summary:** The dialog says where the report goes
- **From:** MM story 062 ("Nothing leaves this iPad"), story 040 ("nothing leaves the Mac")
- **Status:** `options.privacyNote`, shown under "Attached automatically". Verified by typecheck.

#### Use Case:
- **As someone** whose screen may show health data, places or a journal
- **I want to** see that the report stays on the device until the developer pulls it
- **so that** I report freely

#### Acceptance Criteria:
- **Scenario:** The note
- **Given:** the app set `privacyNote: "Nothing leaves this iPad."`
- **When:** the dialog opens
- **Then:** the line shows under what is attached

---

### User Story 009:

- **Summary:** A simulator can make reports without a hand (technical)
- **From:** EA `SWING_BUG` (story 026), CG `GRABBER_BUG` and `GRABBER_SHAKE_AFTER` (story 142)
- **Status:**
  - `BugLaunchHooks` is verified on the host by `launchHooksParseNotesAndShakeAfter`.
  - `BugReporter.runLaunchHooks` is verified by typecheck.
  - `scripts/smoke-lib.sh`, the shared plumbing for an app's smoke script (EA, CG and MM's rules), is verified on the
    host by `scripts/tests/test_smoke_lib.py` with a stub simctl. A real app's smoke script on it is still to come.
  - `scripts/with-simulator.sh` shares the Mac's simulators across repos by lock (bug-9b5; ea-0gr, mmn-5vb): a lock per
    simulator, a cap on the booted count, idle ones reclaimed and held ones never touched. Verified on the host by
    `scripts/tests/test_with_simulator.py` with a fake simctl; a live check beside Context Grabber's lanes comes with
    the apps' bumps.
  - bug-44r: each simctl call it makes has a time limit (`scripts/bounded.sh`), so a stalled boot, list or shutdown
    never holds the gate or the name's lock for good. Verified on the host by `test_a_boot_that_hangs_*`,
    `test_a_simulator_list_that_hangs_*`, `test_a_booted_list_that_hangs_*` and `test_a_shutdown_that_hangs_*` (fake
    simctl that sleeps) and
    `scripts/tests/test_bounded.py`.

#### Use Case:
- **As an** agent verifying a change on the simulator
- **I want to** have the app save a report, or open the dialog, from an environment variable
- **so that** the check asserts on the log and the files instead of tapping

#### Acceptance Criteria:
- **Scenario:** Two reports from the hook
- **Given:** `launchHookPrefix: "APP"`
- **When:** the app launches with `SIMCTL_CHILD_APP_BUG="first|second"`
- **Then:**
  - two reports are saved about two seconds after launch, each with the screenshot;
  - the log has `bug_hook` and two `bug_report` lines.

- **Scenario:** A smoke check that cannot pass by accident
- **Given:** a smoke script on `scripts/smoke-lib.sh`
- **When:** the app crashes before it logs, the launch writes no new log, a step logs `error`, or the scripted flow
  stops before `selftest_finished`
- **Then:** the run fails and names why. An older launch's log never satisfies the check.

- **Scenario:** Several repos share the Mac's simulators
- **Given:** another repo keeps its simulators booted, some busy (their locks held) and some idle
- **When:** an app's check claims its own simulator with `scripts/with-simulator.sh`
- **Then:**
  - it boots beside them while the booted count is under the Mac's cap;
  - at the cap it shuts down only idle simulators to make room, and waits while every booted one is held;
  - a busy simulator of another repo is never shut down, and the app's own is shut down when the check ends.

- **Scenario:** simctl stalls while a lock is held
- **Given:** a boot, a list of the available or booted simulators, or a shutdown that never returns
- **When:** its time limit passes (600 s for the boot, 120 s for the others; `BUG_KIT_SIM_BOOT_TIMEOUT`,
  `BUG_KIT_SIMCTL_TIMEOUT`)
- **Then:** the call is stopped and says which call did not finish within how long; a stalled boot is a failed boot
  (exit 1), a stalled list of simulators (available or booted) fails closed (69), and the gate and the name's lock are let go for the next run.

### Remove a screenshot before saving

**Issues:** #14

The screenshot thumbnail has an accessible “Remove screenshot” button. Removing it keeps the note and context but saves no screenshot path or `screen.png`, and the `bug_report` event includes `screenshot_dropped: true`. “Log it and another” retains this choice for `.keepMoment`; `.recapture` and a new presentation capture fresh evidence. Host coverage: `screenshotDropPersistsForSameMomentAndResetsOnRecapture`, `droppedScreenshotIsAbsentFromSavedReportAndFolder`.

### Delay automatic launch reports for cold startup

**Issues:** #19

Given `<PREFIX>_BUG` notes and `<PREFIX>_BUG_AFTER=10`, reports capture evidence after ten seconds instead of the default two. Invalid, negative, non-finite and over-one-day values retain the default; zero is accepted. A delay without notes does not save reports. Host coverage: `automaticReportDelayDefaultsToTwoSeconds`, `automaticReportDelayAcceptsOnlyFiniteNonnegativeValues`, `shakeDelayAcceptsOnlyBoundedNonnegativeValues`. EA's cold-launch smoke check can set `SWING_BUG_AFTER` and verify that the clip's load event precedes the report.

### Choose the microphone and transcription service

**Issues:** #1, #48, #163 (EA #429); beads bug-9j5, bug-ig8, bug-c7k

With dictation enabled, the report offers Automatic and an explicit “Refresh microphones” action to load iOS inputs. Opening a report does not reconfigure audio. The saved input preference applies to a fresh dictation and shows as “Saved microphone” until refreshed. Missing inputs are cleared on refresh, and a fresh dictation whose saved microphone is no longer connected (an unplugged USB receiver, say) listens on Automatic instead of failing, clears the saved choice and logs `dictation_input_unavailable` with the missing input (#163); an interruption during capture stops dictation without erasing text, and a route change is followed (#142). Apple Speech is the default, while a host factory can choose Deepgram or another streaming provider. Cloud providers skip Apple Speech authorization. Typed words and finalized speech survive interim revisions; save waits for final words, and canceled permission/network callbacks cannot alter another report.

Host coverage (Foundation, `swift test`): `DictationProviderTests.swift` verifies transport, Deepgram handshake credentials, segment revisions, final flushing and cancellation. `DictationRulesTests.swift` verifies Apple's quiet end after Stop and that discovery stays active only for plain ambient/`.mixWithOthers` hosts (it runs on Linux too). Host coverage on the Mac (`swift test`, macOS only, since `NoteDictation` needs Combine): `NoteDictationTests.swift` uses a fake capture, provider and permissions to verify selected input, a saved microphone shown before any explicit refresh, no microphone discovery or capture while the host records (including when it starts recording during permission or provider startup), final text before save, no saved report when dictation on an empty note fails or hears nothing, permission cancellation, service failure, a start failure keeping its error's words, domain and code (#117, `dictationStartFailureKeepsTheErrorThatCausedIt`), a microphone that refuses to start naming its case (`microphone_unavailable`, `no_audio_format`) and copying the stage, the session's category, mode and route, the inputs on offer, the input format's sample rate and channels, and speech authorisation (#163, `dictationCaptureStartFailureCarriesItsAudioState`, `dictationProviderStartFailureCopiesNoStaleCaptureState`), and disappeared-input fallback, on refresh and at start (`dictationUnpluggedSavedMicrophoneFallsBackToAutomaticAtStart`). That the real capture fills those fields, and an unplugged receiver falling back on the phone, are device checks still to do. Physical mic routes and live vendor transcription need separate device/service verification.

### See the input level, and choose the microphone, on every voice input

**From:** Every voice input should have a mic selector and show the audio input level.
**Issues:** beads bug-0b9
**Status:** PR #99 (1d88f6b, 7e737a6, fb02ef1). The level arithmetic (silence, full scale, the dB mapping,
smoothing, about 20 updates a second, a peak between updates) is verified on the host by `DictationLevelTests`. The
level rising with sound and returning to empty on finish, on cancel, and for audio drained after finish begins is
verified on the Mac host by `NoteDictationTests`. The controls and the integration example are verified by
typecheck. A real voice moving the meter, and the controls on screen, are device checks still to do.

- **As someone** speaking a note or a message into any of the apps
- **I want to** see a level that moves with my voice, and choose the microphone right beside the mic button
- **so that** I know at once whether I am heard, and by which microphone, before I say a whole sentence to nothing

- **Scenario:** The level moves with my voice
- **Given:** dictation is on and I tap the microphone
- **When:** I speak, then stop
- **Then:**
  - the meter rises as I speak and falls back smoothly when I stop, without flicker;
  - it redraws about fifteen to twenty times a second, not once per audio buffer;
  - silence reads as empty and a full-scale signal as full.

- **Scenario:** Not listening
- **Given:** voice input is stopped, finishing, cancelled or failed
- **Then:** the meter is empty.

- **Scenario:** The same controls in every app
- **Given:** an app with its own voice input button built on BugKit's dictation
- **When:** it puts BugKit's voice input controls beside its button
- **Then:** it shows the same level meter and the same microphone picker as the report dialog (Automatic, the inputs
  iOS offers, Refresh microphones), with the same rules: a pick applies to the next dictation, and the picker is off
  while listening or while the app holds the microphone.

- **Scenario:** The report dialog
- **Given:** `options.dictation` is on
- **When:** the report dialog opens
- **Then:** the microphone picker and the level meter sit under the note.

### Report private-text apps without automatic screen images

With `captureScreenshots = false`, opening a report and launch-hook saving skip the renderer. The issue note and app-provided state still save; automatic screen images are neither displayed nor written. The default remains capture enabled. `ScreenshotPrivacyTests` verifies the lazy capture gate and persisted metadata on the host; its iOS-only case drives the real sheet and launch hook. Dictation, accessibility and interaction recording remain separately configurable.

### Keep one screen out of a report

- **Issues:** bug-d7ej
- **Status:** the `keptOutOfBugReports()` modifier. The rule is host-tested (`aScreenKeepsOutWhileItShowsAndForAMomentAfter`); `ReportKeepOutUITests` runs the shake, the button, the launch hook, an automatic report and a closing screen on the simulator. A device check in an app is still to do.

- **Given:** a screen that keeps itself out is showing
- **When:** a report is opened by a shake or the button, or saved by a launch hook
- **Then:** it has no picture, its accessibility tree is empty, and its context says "no screenshot: this screen keeps itself out", in the dialog and in the filed issue, so nobody takes it for a fault
- **And:** the note, the app's context and files, the session log and the interaction breadcrumbs are attached as always

- **Given:** the app files an automatic report meanwhile
- **Then:** its accessibility tree is empty too and says that the screen keeps itself out (an automatic report never has a picture)

- **Given:** a report opened just as that screen closes
- **Then:** it still has no picture or tree, because a picture is the last frame drawn; one second later reports have both again

### Pull evidence from an App Group

An app can give its store, log and crash capture the App Group's `Documents` directory. A listener entry with `app_group` reads that group's report index, report folders, logs and crashes using `appGroupDataContainer`. An entry without it retains `appDataContainer`. `scripts/pull-reports.sh` and its `--check` use the same domain for every copy, including `pull_extra`. Fake-tool listener and pull-reports tests verify the actual command arguments, identifier validation and that `--check` lists the group's unfiled reports. Paired-device entitlement/access checks remain a separate device verification.

### One call at launch sets BugKit up

- **Summary:** An iOS app sets BugKit up with one call and one view modifier, the same way in every app (technical)
- **From:** the bug-kit review of 2026-12-14, finding 10 (every app hand-wired eight steps and they drifted: two never
  pruned logs, none prepared delivery before the dialog). Spec:
  [2026-12-14-bugkit-start-design.md](../superpowers/specs/2026-12-14-bugkit-start-design.md).
- **Issues:** bug-buu, bug-fcm
- **Status:** `BugKit.start` and `BugKitSession`; verified on the host by `BugKitStartTests` (the log, crash capture,
  the prune, delivery prepared and started and restarted on foreground, one launch per process, the app's own log)
  and by the iOS and watchOS Swift 6 typecheck of `Tests/Adoption/StartAdoption.swift`. The launch hooks' once-per-launch
  guard is verified by typecheck only. No app uses it yet: moving the apps is a follow-up per app.
  - bug-fcm: a restart that arrives while a delivery pass is running is no longer dropped; the pass runs once more
    before going idle. Verified on the host by `startDuringAnInFlightPassIsNotLost` (the pass held mid-upload) and
    `unstageableEvidenceStopsRetryingUntilStartOrNewReport`, which now waits on the outbox instead of a clock
    (1,000 repetitions each). A device check is still to do.

#### Use Case:
- **As the** agent adding BugKit to an app, or keeping seven apps in step
- **I want** one call at launch that opens the log, catches crashes, prunes logs, delivers over iCloud and makes the
  reporter
- **so that** no app forgets a step and every app behaves the same

#### Acceptance Criteria:
- **Scenario:** A new app
- **Given:** an iOS app calls `BugKit.start` with a prefix and attaches the reporter with `.bugReporting`
- **Then:** a shake opens the report dialog, the report names the session log, a crash comes back, logs older than 30
  days that no report names are deleted, and the launch log has one `bugkit_start` line saying what was set up.

- **Scenario:** iCloud delivery
- **Given:** a container is passed
- **Then:** reports saved before the first opt-in stay local, later reports are queued, and delivery starts at launch
  and again at each foreground (`bugkit_delivery_restart`); with no container nothing touches CloudKit.

- **Scenario:** The app comes back while delivery is still running
- **Given:** a report's evidence was missing when a delivery pass tried it, and the pass has not finished yet
- **When:** the evidence lands and the app comes back to the foreground before that pass ends
- **Then:** the report is sent once that pass ends, without another foreground or another report.

- **Scenario:** The opt-in boundary cannot be recorded
- **Given:** a container is passed and recording the opt-in boundary keeps failing
- **Then:** `bugkit_start` logs an `error` (`where: "bugkit_start_delivery"`), and reports are saved locally only and
  reach the Mac by the cable pull.

- **Scenario:** One storage root
- **Given:** the app passes a store (an App Group's, say)
- **Then:** the session log, crash files, the prune and delivery all use that store's folder; an app's own log from
  anywhere else gets an `error` line (`where: "bugkit_start_log"`) and a log is opened in the store instead.

- **Scenario:** Started twice
- **Given:** the app calls `BugKit.start` again in the same process
- **Then:** it gets the first session back: one log, one crash handler, and a `bugkit_start` line with `again: true`.

- **Scenario:** Launch hooks once
- **Given:** a simulator launch with `<PREFIX>_BUG="a|b"`, and an app that also calls `runLaunchHooks()` itself
- **Then:** exactly two reports are saved.

- **Scenario:** An app wired by hand
- **Given:** an app that sets the pieces up one by one
- **When:** it takes this BugKit
- **Then:** it builds with no new warnings and behaves as before.
