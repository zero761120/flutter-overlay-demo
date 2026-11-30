// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Floating Ball Demo';

  @override
  String get permOverlay => 'Overlay permission';

  @override
  String get permOverlayGrant => 'Grant overlay permission';

  @override
  String get permA11y => 'Accessibility service (tap / screenshot)';

  @override
  String get permA11yGrant => 'Enable accessibility service';

  @override
  String get ballRunning => 'Floating ball running';

  @override
  String get ballShow => 'Show floating ball';

  @override
  String get ballClose => 'Close floating ball';

  @override
  String get sendToBall => 'Send message to ball';

  @override
  String get actionLog => 'Activity log';

  @override
  String get clear => 'Clear';

  @override
  String get actionLogEmpty => '(what the ball does shows up here)';

  @override
  String helloFromApp(String time) {
    return 'Hello from the app $time';
  }

  @override
  String get menuTitle => 'Floating menu';

  @override
  String get targetUnset => 'No tap target set';

  @override
  String targetAt(String x, String y) {
    return 'Tap target ($x, $y)';
  }

  @override
  String get a11yHint =>
      'Enable this app\'s accessibility service in Settings → Accessibility first';

  @override
  String get dispatchFailed =>
      'Dispatch failed: turn this app\'s accessibility service off and on again in Settings → Accessibility';

  @override
  String fromApp(String message) {
    return 'App: $message';
  }

  @override
  String snapEdge(String state) {
    return 'Snap to edge: $state';
  }

  @override
  String get on => 'on';

  @override
  String get off => 'off';

  @override
  String get setTarget => 'Set tap target';

  @override
  String get startClicking => 'Start auto tap';

  @override
  String get stopClicking => 'Stop auto tap';

  @override
  String get screenshot => 'Screenshot';

  @override
  String get backToApp => 'Back to app';

  @override
  String get pickHint => 'Tap where you want the auto tap';

  @override
  String logSetTarget(String x, String y) {
    return 'Tap target set ($x, $y)';
  }

  @override
  String logStartClicking(int ms) {
    return 'Auto tap started (every ${ms}ms)';
  }

  @override
  String get recordFlow => 'Record a flow';

  @override
  String recordStop(int n) {
    return 'Stop recording ($n steps)';
  }

  @override
  String get logRecordStart => 'Flow recording started';

  @override
  String logRecordSaved(String path, int n) {
    return 'Saved: $path ($n steps)';
  }

  @override
  String get clearRecordings => 'Clear recordings';

  @override
  String logRecordingsCleared(int n) {
    return 'Cleared $n recording(s)';
  }

  @override
  String get recordings => 'Recordings';

  @override
  String get recordingsEmpty => 'No recordings yet';

  @override
  String stepsCount(int n) {
    return '$n steps';
  }

  @override
  String get showRaw => 'Show raw JSON';

  @override
  String get hideRaw => 'Hide raw JSON';

  @override
  String get clicksOnly => 'Taps only';

  @override
  String get allSteps => 'All steps';

  @override
  String get solveMeowdoku => 'Solve MeowDoku / Find Bombs';

  @override
  String get solutionTitle => 'Solution';

  @override
  String get solveFailedTitle => 'Couldn\'t solve';

  @override
  String get solveNoGrid =>
      'No puzzle grid on screen. Try again on a level screen.';

  @override
  String solveGridMismatch(int rows, int cols) {
    return 'Grid misread: found $rows rows and $cols columns';
  }

  @override
  String solveRegionMismatch(int found, int expected) {
    return 'Regions misread: found $found colors, expected $expected';
  }

  @override
  String get solveNoSolution =>
      'No solution for the board as read; a color was likely misread';

  @override
  String get solveAmbiguous =>
      'More than one solution for the board as read; a cell was likely misread';

  @override
  String get solveNoGridFindBombs =>
      'No Find Bombs board on screen: press Start in the middle of the board first, and make sure no dialog covers it';

  @override
  String get solveGridUnreadable =>
      'Found the board but couldn\'t count its cells; try again';

  @override
  String solveRegionCountMismatch(int found, int expected) {
    return 'Regions misread: found $found regions, expected $expected';
  }

  @override
  String get solveBorderMismatch =>
      'Regions misread: a region border was read wrong';

  @override
  String get screenshotNoAccess =>
      'Accessibility service not ready (common right after an app update): in Settings → Accessibility, turn this app\'s service off and on again';

  @override
  String get screenshotTooFrequent =>
      'Screenshots too frequent, try again shortly';

  @override
  String get screenshotSecure => 'This screen blocks screenshots';

  @override
  String get screenshotUnsupported => 'Requires Android 11 or later';

  @override
  String screenshotFailed(String reason) {
    return 'Screenshot failed: $reason';
  }

  @override
  String logSolved(int n) {
    return 'Solved a $n×$n board';
  }

  @override
  String get fillSolution => 'Fill';

  @override
  String get fillBoardChanged =>
      'The board differs from the one just solved; solve again';

  @override
  String fillWrongCat(int row, int col) {
    return 'Row $row, column $col looks like it has a cat, but that cell is not in the answer — most likely a misread. Check the board and solve again';
  }

  @override
  String logFilled(int n) {
    return 'Fill-in done: placed $n cat(s)';
  }

  @override
  String fillWrongBomb(int row, int col) {
    return 'Row $row, column $col looks like a dug-up bomb monster, but that cell is not in the answer — most likely a misread. Check the board and solve again';
  }

  @override
  String get fillItemMode =>
      'An item is still active (its button is lit): tap that item button to cancel it, then solve and Fill again — otherwise the first tap would use up the item';

  @override
  String logFilledBombs(int n) {
    return 'Fill-in done: dug up $n bomb monster(s)';
  }

  @override
  String logFillStopped(int n, String game) {
    String _temp0 = intl.Intl.selectLogic(game, {
      'bombs': '$n dug up',
      'other': '$n placed',
    });
    return 'Fill-in stopped midway: the floating ball was closed ($_temp0)';
  }

  @override
  String fillLeftApp(int n, String game) {
    String _temp0 = intl.Intl.selectLogic(game, {
      'bombs': '$n dug up',
      'other': '$n placed',
    });
    return 'Fill-in stopped midway: another app came to the front ($_temp0)';
  }

  @override
  String fillCancelled(int n, String game) {
    String _temp0 = intl.Intl.selectLogic(game, {
      'bombs': '$n dug up',
      'other': '$n placed',
    });
    return 'Fill-in stopped midway: the system cancelled a tap ($_temp0). Touching the screen while it taps may do this; if it keeps happening, turn this app\'s service off and on again in Settings → Accessibility';
  }

  @override
  String fillNoFront(int n, String game) {
    String _temp0 = intl.Intl.selectLogic(game, {
      'bombs': '$n dug up',
      'other': '$n placed',
    });
    return 'Fill-in stopped: couldn\'t tell which app is in front, so it stopped rather than tap somewhere else ($_temp0)';
  }
}
