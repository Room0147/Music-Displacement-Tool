import QtQuick 2.9
import MuseScore 3.0
import FileIO 3.0
import QtQuick.Controls 2.2
import QtQuick.Window 2.2

MuseScore {
    id: window
    version: "1.0"
    description: "Displaces a written drum groove by successive note values and writes each displaced copy as a new system."
    title: "Music Displacement Tool"
    categoryCode: "composing-arranging-tools"
    requiresScore: true
    onRun: {
        var r = getSelectionRange()
        windowTotalTicks = r.endTick - r.startTick
        try {
            windowPageWidth = curScore.style.value("pageWidth")
            windowLeftMargin = curScore.style.value("pageOddLeftMargin")
        } catch (errPage) {
            // keep the default page values if the page style can't be read
        }
        windowTuplet1 = longestTupletSpanOf(readGroove(r.startTick, r.endTick, r.staffIdx, 0, false))
        var v2events = readGroove(r.startTick, r.endTick, r.staffIdx, 1, false)
        windowTuplet2 = longestTupletSpanOf(v2events)
        windowHasVoice2 = v2events.length > 0
        if (!windowHasVoice2) chosenVoices = 1
        settingsWindow.show()
    }

    FileIO {
        id: outFile
        source: "C:/Users/Me/Documents/MuseScore4/Plugins/MusicDisplacementTool/output.txt"
        onError: console.log(msg)
    }

    property int eighthTicks: 240
    property int hitDurationTicks: 240   // detected automatically at run time from the groove's finest subdivision; this value is only a fallback
    property real systemDistanceSp: 13.0   // space between systems
    property real staffSpaceInches: 0.065   // staff space in inches. Smaller = more measures fit on one system
    property int displacedVoices:  1  // which voice gets displaced: 1 = voice 1 only, 2 = voice 2 only, 3 = both
    property int displacementUnitTicks: 240  // ticks per displacement unit (240 = eighth note, 480 = quarter note, etc.)
    property int displacementDirection: 1 // 1 = forward, -1 = backward
    property int displacementStepCount: 1 // how many units to shift per iteration
    property int displacementIterationCount: -1  // -1 = ALL (full cycle), or a specific positive count
    property int windowTotalTicks: 0   // groove length, read when the settings window opens
    property int chosenUnit: 240       // note value picked in the settings window
    property int chosenVoices: 3       // voices picked in the settings window (1, 2 or 3 = both)
    property int chosenDirection: 1    // direction picked in the settings window (1 forward, -1 backward)
    property bool chosenAllIterations: true   // true = all iterations (full cycle)
    property int windowTuplet1: 0      // longest tuplet span in voice 1 (ticks), 0 = none
    property bool narrowPage: false           // true = larger right page margin to shorten the systems
    property real defaultSystemDistance: 13.0   // used to decide when to show the explanation
    property real defaultStaffSpace: 0.065      // used to decide when to show the explanation
    property real rightMarginInches: 4.25     // right margin used when narrowPage is on
    property real windowPageWidth: 8.5        // page width in inches, read when the settings window opens
    property real windowLeftMargin: 0.59      // odd-page left margin in inches
    property int windowTuplet2: 0      // longest tuplet span in voice 2 (ticks), 0 = none
    property bool windowHasVoice2: true   // false when voice 2 has no notes in the groove
    property bool pairQuarterBeats: false   // true for x/4 meters with more than 3 beats: pair beats 1+2, 3+4, ...

    property bool debugLogging: false   // false = log only errors, warnings and skipped blocks (faster runs)

    function appendLog(text) {
        if (!debugLogging && !/^\s*(ERROR|WARNING|SKIPPING|could not|Done|final barline: no|lineBreak: no)/.test(text)) return;
        var existing = "";
        try { existing = outFile.read(); } catch (e) { existing = ""; }
        outFile.write(existing + text);
    }

    function getSelectionRange() {
        var cursor = curScore.newCursor();
        cursor.rewind(1);
        var startTick = cursor.tick;
        var startStaff = cursor.staffIdx;
        cursor.rewind(2);
        var endTick = cursor.tick;
        if (endTick === 0) {
            endTick = curScore.lastSegment.tick;
        }
        return { startTick: startTick, endTick: endTick, staffIdx: startStaff };
    }

    function gcd(a, b) {
        a = Math.abs(a);
        b = Math.abs(b);
        while (b !== 0) {
            var t = b;
            b = a % b;
            a = t;
        }
        return a;
    }

    function longestTupletSpanOf(events) {
        var spans = {};
        var longest = 0;
        for (var i = 0; i < events.length; i++) {
            var ev = events[i];
            if (!ev.tupletGroupId) continue;
            var evEnd = ev.pos + ev.lengthTicks;
            if (!spans[ev.tupletGroupId]) {
                spans[ev.tupletGroupId] = { start: ev.pos, end: evEnd };
            } else if (evEnd > spans[ev.tupletGroupId].end) {
                spans[ev.tupletGroupId].end = evEnd;
            }
        }
        for (var g in spans) {
            var s = spans[g].end - spans[g].start;
            if (s > longest) longest = s;
        }
        return longest;
    }

    function getMeasureBoundaries(startTick, endTick, staffIdx) {
        var boundaries = [];
        var cursor = curScore.newCursor();
        cursor.rewind(0);
        cursor.staffIdx = staffIdx;
        cursor.voice = 0;
        cursor.rewindToTick(startTick);
        var guard = 0;
        while (cursor.tick < endTick && guard < 200) {
            boundaries.push(cursor.tick - startTick);
            if (!cursor.nextMeasure()) break;
            guard++;
        }
        boundaries.push(endTick - startTick);
        return boundaries;
    }

    function readGroove(startTick, endTick, staffIdx, voiceIdx, capDuration) {
        var events = [];
        var cursor = curScore.newCursor();
        cursor.rewind(0);
        cursor.staffIdx = staffIdx;
        cursor.voice = voiceIdx;
        cursor.rewindToTick(startTick);
        var guard = 0;
        var tupletGroupCounter = 0;
        var tupletRemaining = 0;
        while (cursor.segment && cursor.tick < endTick && guard < 1000) {
            var el = cursor.element;
            if (el && ((el.notes && el.notes.length > 0) || (el.type === Element.REST && el.tuplet))) {
                var pitches = [];
                var headGroups = [];
                for (var n = 0; el.notes && n < el.notes.length; n++) {
                    pitches.push(el.notes[n].pitch);
                    headGroups.push(el.notes[n].headGroup);
                }
                var lengthTicks = Math.round((el.duration.numerator / el.duration.denominator) * 4 * 480);
                if (capDuration) {
                    lengthTicks = Math.min(lengthTicks, hitDurationTicks);
                }
                var curTupletNum = el.tuplet ? el.tuplet.actualNotes : 0;
                var curTupletDen = el.tuplet ? el.tuplet.normalNotes : 0;
                if (curTupletNum) {
                    lengthTicks = Math.round(lengthTicks * curTupletDen / curTupletNum);
                }
                var groupId = 0;
                if (curTupletNum) {
                    if (tupletRemaining <= 0) {
                        tupletGroupCounter++;
                        tupletRemaining = curTupletNum;
                    }
                    groupId = tupletGroupCounter;
                    tupletRemaining--;
                } else {
                    tupletRemaining = 0;
                }
                events.push({
                    pos: cursor.tick - startTick,
                    lengthTicks: lengthTicks,
                    pitches: pitches,
                    headGroups: headGroups,
                    tupletNum: curTupletNum,
                    tupletDen: curTupletDen,
                    tupletGroupId: groupId,
                    isRest: (el.type === Element.REST),
                    beamMode: el.beamMode
                });
            }
            cursor.next();
            guard++;
        }
        return events;
    }

    function detectFinestSubdivision(startTick, endTick, staffIdx, voiceIdx) {
        var minLen = -1;
        var cursor = curScore.newCursor();
        cursor.rewind(0);
        cursor.staffIdx = staffIdx;
        cursor.voice = voiceIdx;
        cursor.rewindToTick(startTick);
        var guard = 0;
        while (cursor.segment && cursor.tick < endTick && guard < 1000) {
            var el = cursor.element;
            if (el && el.notes && el.notes.length > 0) {
                var lengthTicks = Math.round((el.duration.numerator / el.duration.denominator) * 4 * 480);
                if (minLen === -1 || lengthTicks < minLen) {
                    minLen = lengthTicks;
                }
            }
            cursor.next();
            guard++;
        }
        return (minLen === -1) ? hitDurationTicks : minLen;
    }

    function getDownbeatStarts(startTick, endTick) {
        var downbeats = [];
        var cursor = curScore.newCursor();
        cursor.rewind(0);
        cursor.staffIdx = 0;
        cursor.voice = 0;
        cursor.rewindToTick(startTick);
        var guard = 0;
        while (cursor.tick < endTick && guard < 200) {
            var measure = cursor.measure;
            var ts = measure.timesigActual;
            var measureStart = measure.firstSegment.tick;
            var hasNext = cursor.nextMeasure();
            var measureEnd = hasNext ? cursor.tick : endTick;

            var pulseTicks = (ts.denominator === 8) ? eighthTicks : (eighthTicks * 2);
            for (var g = measureStart; g < measureEnd; g += pulseTicks) {
                if (g >= startTick && g < endTick) {
                    downbeats.push(g - startTick);
                }
            }
            if (!hasNext) break;
            guard++;
        }
        return downbeats;
    }

    function getBeatGroups(startTick, endTick) {
        var groups = [];
        var cursor = curScore.newCursor();
        cursor.rewind(0);
        cursor.staffIdx = 0;
        cursor.voice = 0;
        cursor.rewindToTick(startTick);
        var guard = 0;
        while (cursor.tick < endTick && guard < 200) {
            var measure = cursor.measure;
            var ts = measure.timesigActual;
            var measureStart = measure.firstSegment.tick;
            var hasNext = cursor.nextMeasure();
            var measureEnd = hasNext ? cursor.tick : endTick;

            var groupTicks = 0;
            if (ts.denominator === 8) {
                groupTicks = (ts.numerator % 3 === 0) ? (eighthTicks * 3) : (eighthTicks * 2);
            } else if (ts.denominator === 4) {
                groupTicks = (hitDurationTicks < eighthTicks) ? (eighthTicks * 2) : (eighthTicks * 4);
            }

            if (groupTicks > 0) {
                for (var g = measureStart; g < measureEnd; g += groupTicks) {
                    var groupEnd = Math.min(g + groupTicks, measureEnd);
                    if (g >= startTick && g < endTick) {
                        groups.push({ start: g - startTick, end: groupEnd - startTick });
                    }
                }
            }
            if (!hasNext) break;
            guard++;
        }
        return groups;
    }

    function mergeShortRestsIntoNotes(events, totalTicks, downbeats, boundaries) {
        var beatStarts = {};
        for (var i = 0; i < downbeats.length; i++) {
            beatStarts[downbeats[i]] = true;
        }
        for (var e = 0; e < events.length; e++) {
            var cur = events[e];
            if (cur.tupletNum) continue;
            var nextPos = (e + 1 < events.length) ? events[e + 1].pos : totalTicks;
            var gapStart = cur.pos + cur.lengthTicks;
            var gap = nextPos - gapStart;
            var newEnd = gapStart + hitDurationTicks;

            if (cur.lengthTicks !== hitDurationTicks || gap < hitDurationTicks) continue;
            if (beatStarts.hasOwnProperty(gapStart)) continue;

            var crossesBoundary = false;
            for (var b = 0; b < boundaries.length; b++) {
                if (boundaries[b] > cur.pos && boundaries[b] < newEnd) {
                    crossesBoundary = true;
                    break;
                }
            }
            if (crossesBoundary) continue;

            cur.lengthTicks += hitDurationTicks;
        }
        return events;
    }    

    function collectStaffItems(staffIdx, startTick, endTick, voiceIdx) {
        var items = [];
        var cursor = curScore.newCursor();
        cursor.rewind(0);
        cursor.staffIdx = staffIdx;
        cursor.voice = voiceIdx;
        cursor.rewindToTick(startTick);
        var guard = 0;
        while (cursor.segment && cursor.tick < endTick && guard < 2000) {
            var el = cursor.element;
            if (el) {
                var lenTicks = Math.round((el.duration.numerator / el.duration.denominator) * 4 * 480);
                items.push({
                    tick: cursor.tick,
                    isRest: (el.type === Element.REST),
                    lenTicks: lenTicks,
                    isTuplet: !!el.tuplet
                });
            }
            cursor.next();
            guard++;
        }
        return items;
    }

    function applyCompoundBeaming(staffIdx, startTick, endTick, beatGroups, voiceIdx) { 
        if (beatGroups.length === 0) return;

        var items = collectStaffItems(staffIdx, startTick, endTick, voiceIdx);
        var targets = [];

        for (var j = 1; j < items.length - 1; j++) {
            var cur = items[j];
            var prev = items[j - 1];
            var next = items[j + 1];
            var relTick = cur.tick - startTick;
            var relEnd = relTick + cur.lenTicks;

            var inGroupInterior = false;
            for (var g = 0; g < beatGroups.length; g++) {
                var grp = beatGroups[g];
                if (relTick > grp.start && relEnd < grp.end) {
                    inGroupInterior = true;
                    break;
                }
            }

            if (cur.isRest && cur.lenTicks <= eighthTicks && inGroupInterior &&
                !prev.isRest && prev.lenTicks < 480 && prev.tick + prev.lenTicks === cur.tick &&
                !next.isRest && next.lenTicks < 480 && next.tick === cur.tick + cur.lenTicks) {
                targets.push(cur.tick);
            }
        }

        appendLog("staff " + staffIdx + " targets=" + targets.join(",") + "\n");
        for (var t = 0; t < targets.length; t++) {
            var seekCursor = curScore.newCursor();
            seekCursor.rewind(0);
            seekCursor.staffIdx = staffIdx;
            seekCursor.voice = voiceIdx;
            seekCursor.rewindToTick(targets[t]);
            if (seekCursor.element) {
                seekCursor.element.beamMode = Beam.MID;
                appendLog("  set beamMode on tick=" + targets[t] + " actual beamMode=" + seekCursor.element.beamMode + "\n");
            } else {
                appendLog("  no element found at tick=" + targets[t] + "\n");
            }
        }

        for (var g2 = 0; g2 < beatGroups.length; g2++) {
            var groupStartTick = beatGroups[g2].start + startTick;
            var groupEndTick = beatGroups[g2].end + startTick;
            var searchTick = groupStartTick;
            var chordsInGroup = 0;
            var lastHandledTick = -1;
            var groupHasTuplet = false;
            var groupChords = [];
            for (var it = 0; it < items.length; it++) {
                var item = items[it];
                if (item.tick < groupStartTick || item.tick >= groupEndTick) continue;
                if (item.isTuplet) groupHasTuplet = true;
                if (!item.isRest && item.lenTicks < 480) groupChords.push(item);
            }
            if (!groupHasTuplet) {
                var prevEnd = -1;
                for (var ct = 0; ct < groupChords.length; ct++) {
                    var gc = groupChords[ct];
                    var joined = (ct > 0) && (gc.tick === prevEnd || targets.indexOf(prevEnd) >= 0);
                    var chordCursor = curScore.newCursor();
                    chordCursor.rewind(0);
                    chordCursor.staffIdx = staffIdx;
                    chordCursor.voice = voiceIdx;
                    chordCursor.rewindToTick(gc.tick);
                    if (chordCursor.element && chordCursor.element.type === Element.CHORD) {
                        chordCursor.element.beamMode = joined ? Beam.MID : Beam.BEGIN;
                        appendLog("  set beamMode=" + (joined ? "MID" : "BEGIN") + " on tick=" + chordCursor.tick + " (group start=" + groupStartTick + ")\n");
                        chordsInGroup++;
                    }
                    prevEnd = gc.tick + gc.lenTicks;
                }
                searchTick = groupEndTick;
            }
            while (searchTick < groupEndTick) {
                var breakCursor = curScore.newCursor();
                breakCursor.rewind(0);
                breakCursor.staffIdx = staffIdx;
                breakCursor.voice = voiceIdx;
                breakCursor.rewindToTick(searchTick);
                var chordTicks = 0;
                if (breakCursor.element && breakCursor.element.duration) {
                    chordTicks = Math.round((breakCursor.element.duration.numerator / breakCursor.element.duration.denominator) * 4 * 480);
                }
                if (breakCursor.element && breakCursor.element.type === Element.CHORD && chordTicks < 480 && breakCursor.tick !== lastHandledTick) {
                    breakCursor.element.beamMode = (chordsInGroup === 0) ? Beam.BEGIN : Beam.MID;
                    appendLog("  set beamMode=" + (chordsInGroup === 0 ? "BEGIN" : "MID") +
                        " on tick=" + breakCursor.tick + " (group start=" + groupStartTick + ")\n");
                    chordsInGroup++;
                    lastHandledTick = breakCursor.tick;
                }
                searchTick += hitDurationTicks;
            }
            if (chordsInGroup === 0) {
                appendLog("  no chord found in group starting tick=" + groupStartTick + "\n");
            }
        }
    }

    function shapeOffPulseNotes(events, totalTicks, beatStarts, boundaries) {
        var pulse = eighthTicks;
        for (var e = 0; e < events.length; e++) {
            var cur = events[e];
            if (cur.tupletNum || cur.isRest) continue;
            if (cur.pos % pulse === 0) continue;
            var groupEnd = totalTicks;
            for (var b = 0; b < boundaries.length; b++) {
                if (boundaries[b] > cur.pos && boundaries[b] < groupEnd) groupEnd = boundaries[b];
            }
            for (var s = 0; s < beatStarts.length; s++) {
                if (beatStarts[s] > cur.pos && beatStarts[s] < groupEnd) groupEnd = beatStarts[s];
            }
            var lastInGroup = !(e + 1 < events.length && events[e + 1].pos < groupEnd);
            var remaining = groupEnd - cur.pos;
            var isSingleValue = [1920, 1440, 960, 720, 480, 360, 240, 180, 120, 90, 60].indexOf(remaining) >= 0;
            if (lastInGroup && isSingleValue) {
                cur.lengthTicks = remaining;
            } else {
                var nextPulse = (Math.floor(cur.pos / pulse) + 1) * pulse;
                cur.lengthTicks = Math.min(cur.lengthTicks, nextPulse - cur.pos);
            }
        }
        return events;
    }

    function capNotesFollowedInGroup(events, totalTicks, groupStarts, boundaries) {
        for (var e = 0; e < events.length - 1; e++) {
            var cur = events[e];
            if (cur.tupletNum || cur.isRest) continue;
            if (cur.lengthTicks <= eighthTicks) continue;
            var groupEnd = totalTicks;
            for (var b = 0; b < boundaries.length; b++) {
                if (boundaries[b] > cur.pos && boundaries[b] < groupEnd) groupEnd = boundaries[b];
            }
            for (var s = 0; s < groupStarts.length; s++) {
                if (groupStarts[s] > cur.pos && groupStarts[s] < groupEnd) groupEnd = groupStarts[s];
            }
            if (events[e + 1].pos < groupEnd) cur.lengthTicks = eighthTicks;
        }
        return events;
    }

    function extendNotesToNextBeat(events, totalTicks, beatStarts, boundaries) {
        for (var e = 0; e < events.length; e++) {
            var cur = events[e];
            if (cur.tupletNum || cur.isRest) continue;
            var limit = (e + 1 < events.length) ? events[e + 1].pos : totalTicks;
            for (var b = 0; b < boundaries.length; b++) {
                if (boundaries[b] > cur.pos && boundaries[b] < limit) limit = boundaries[b];
            }
            for (var s = 0; s < beatStarts.length; s++) {
                if (beatStarts[s] > cur.pos && beatStarts[s] < limit) limit = beatStarts[s];
            }
            if (limit - cur.pos > cur.lengthTicks) cur.lengthTicks = limit - cur.pos;
        }
        return events;
    }

    function mergeBeatGroupsForBlock(beatGroups, events, boundaries) {
        function measureStartOf(tick) {
            var ms = 0;
            for (var b = 0; b < boundaries.length; b++) {
                if (boundaries[b] <= tick) ms = boundaries[b];
            }
            return ms;
        }
        function hasFastEvent(grp) {
            for (var i = 0; i < events.length; i++) {
                var ev = events[i];
                if (ev.pos >= grp.start && ev.pos < grp.end &&
                    (ev.tupletNum || ev.lengthTicks < eighthTicks)) return true;
            }
            return false;
        }
        var merged = [];
        var g = 0;
        while (g < beatGroups.length) {
            var cur = beatGroups[g];
            var next = (g + 1 < beatGroups.length) ? beatGroups[g + 1] : null;
            var canMerge = false;
            if (next && cur.end === next.start &&
                cur.end - cur.start === eighthTicks * 2 &&
                next.end - next.start === eighthTicks * 2) {
                var curMeasure = measureStartOf(cur.start);
                if (measureStartOf(next.start) === curMeasure &&
                    (pairQuarterBeats || boundaries.indexOf(curMeasure + eighthTicks * 8) >= 0) &&
                    (cur.start - curMeasure) % (eighthTicks * 4) === 0 &&
                    !hasFastEvent(cur) && !hasFastEvent(next)) {
                    canMerge = true;
                }
            }
            if (canMerge) {
                merged.push({ start: cur.start, end: next.end });
                g += 2;
            } else {
                merged.push(cur);
                g += 1;
            }
        }
        return merged;
    }

    function restoreBeamModes(events, staffIdx, startTick, voiceIdx) {
        for (var i = 0; i < events.length; i++) {
            var ev = events[i];
            if (ev.beamMode === undefined) continue;
            var c = curScore.newCursor();
            c.rewind(0);
            c.staffIdx = staffIdx;
            c.voice = voiceIdx;
            c.rewindToTick(startTick + ev.pos);
            if (c.element && c.tick === startTick + ev.pos) {
                c.element.beamMode = ev.beamMode;
            }
        }
    }

    function applyTupletBeaming(events, staffIdx, startTick, voiceIdx) {
        var seenGroups = {};
        for (var i = 0; i < events.length; i++) {
            var ev = events[i];
            if (!ev.tupletGroupId) continue;
            if (!seenGroups.hasOwnProperty(ev.tupletGroupId)) {
                seenGroups[ev.tupletGroupId] = true;
                continue;
            }
            if (ev.beamMode === undefined) continue;
            var c = curScore.newCursor();
            c.rewind(0);
            c.staffIdx = staffIdx;
            c.voice = voiceIdx;
            c.rewindToTick(startTick + ev.pos);
            if (c.element && c.tick === startTick + ev.pos) {
                c.element.beamMode = ev.beamMode;
                appendLog("  tuplet beam: tick=" + c.tick + " beamMode=" + ev.beamMode + " now=" + c.element.beamMode + "\n");
            }
        }
    }

    function rotateGroove(events, shiftTicks, totalTicks, boundaries, downbeats) {
        var downbeatSet = {};
        for (var d = 0; d < downbeats.length; d++) {
            downbeatSet[downbeats[d]] = true;
        }
        var groupAnchor = {};
        for (var ga = 0; ga < events.length; ga++) {
            if (events[ga].tupletGroupId && !groupAnchor.hasOwnProperty(events[ga].tupletGroupId)) {
                groupAnchor[events[ga].tupletGroupId] = events[ga].pos;
            }
        }
        var newEvents = [];
        for (var e = 0; e < events.length; e++) {
            var ev = events[e];
            var basePos = ev.tupletGroupId ? groupAnchor[ev.tupletGroupId] : ev.pos;
            var wrappedBase = ((basePos + shiftTicks) % totalTicks + totalTicks) % totalTicks;
            var newPos = (wrappedBase + (ev.pos - basePos) + totalTicks) % totalTicks;
            var nextBoundary = totalTicks;
            for (var b = 0; b < boundaries.length; b++) {
                if (boundaries[b] > newPos && boundaries[b] < nextBoundary) {
                    nextBoundary = boundaries[b];
                }
            }
            if (!ev.tupletNum && !downbeatSet.hasOwnProperty(newPos)) {
                for (var d2 = 0; d2 < downbeats.length; d2++) {
                    if (downbeats[d2] > newPos && downbeats[d2] < nextBoundary) {
                        nextBoundary = downbeats[d2];
                    }
                }
            }
            var maxLen = nextBoundary - newPos;
            var newLen = Math.min(ev.lengthTicks, maxLen);
            if (newLen >= 0) {
                newEvents.push({
                    pos: newPos,
                    lengthTicks: newLen,
                    pitches: ev.pitches,
                    headGroups: ev.headGroups,
                    tupletNum: ev.tupletNum,
                    tupletDen: ev.tupletDen,
                    tupletGroupId: ev.tupletGroupId,
                    isRest: ev.isRest,
                    beamMode: ev.beamMode
                });
            }
        }
        newEvents.sort(function(a, b) { return a.pos - b.pos; });

        for (var i2 = 0; i2 < newEvents.length - 1; i2++) {
            var thisEnd = newEvents[i2].pos + newEvents[i2].lengthTicks;
            if (thisEnd > newEvents[i2 + 1].pos) {
                newEvents[i2].lengthTicks = newEvents[i2 + 1].pos - newEvents[i2].pos;
            }
        }
        newEvents = newEvents.filter(function(ev) { return ev.lengthTicks > 0; });

        return newEvents;
    }

    function fractionFor(lengthTicks) {
        var num = lengthTicks;
        var den = 480 * 4;
        function gcd(a, b) { return b === 0 ? a : gcd(b, a % b); }
        var g = gcd(num, den);
        return { num: num / g, den: den / g };
    }

    function addTimeSigToBlocks(staffIdx, blockStartList, sigNum, sigDen) {
        for (var i = 0; i < blockStartList.length; i++) {
            try {
                var c = curScore.newCursor();
                c.rewind(0);
                c.staffIdx = staffIdx;
                c.voice = 0;
                c.rewindToTick(blockStartList[i]);
                var ts = newElement(Element.TIMESIG);
                ts.timesig = fraction(sigNum, sigDen);
                curScore.startCmd();
                c.add(ts);
                curScore.endCmd();
                appendLog("added time signature " + sigNum + "/" + sigDen + " at tick=" + blockStartList[i] + "\n");
            } catch (errTs) {
                appendLog("could not add time signature at tick=" + blockStartList[i] + ": " + errTs + "\n");
                try { curScore.endCmd(); } catch (errTs2) { }
            }
        }
    }

    function seedRangeFromOriginal(staffIdx, sourceStart, sourceEnd, destStart, useElementSelect) {
        var srcOk = curScore.selection.selectRange(sourceStart, sourceEnd, staffIdx, staffIdx + 1);
        appendLog("seed: selectRange returned=" + srcOk + " isRange=" + curScore.selection.isRange + "\n");
        cmd("copy");

        var destEnd = destStart + (sourceEnd - sourceStart);
        var selectedByElement = false;
        if (useElementSelect) {
            var pasteCursor = curScore.newCursor();
            pasteCursor.rewind(0);
            pasteCursor.staffIdx = staffIdx;
            pasteCursor.voice = 0;
            pasteCursor.rewindToTick(destStart);
            if (pasteCursor.element) {
                curScore.selection.clear();
                curScore.selection.select(pasteCursor.element);
                selectedByElement = true;
            }
        }
        if (!selectedByElement) {
            curScore.selection.selectRange(destStart, destEnd, staffIdx, staffIdx + 1);
        }
        curScore.startCmd();
        cmd("paste");
        curScore.endCmd();
        var pasteCheck = readGroove(destStart, destEnd, staffIdx, 0, false);
        appendLog("seed: after paste, voice 1 events in dest=" + pasteCheck.length + " isRange=" + curScore.selection.isRange + "\n");
    }

    function setFinalBarlineAtBlockEnd(staffIdx, blockStart, numMeasures) {
        var cursor = curScore.newCursor();
        cursor.staffIdx = staffIdx;
        cursor.voice = 0;
        cursor.rewind(0);
        cursor.rewindToTick(blockStart);
        for (var m = 0; m < numMeasures - 1; m++) {
            if (!cursor.nextMeasure()) break;
        }
        var measure = cursor.measure;
        if (!measure || !measure.lastSegment) {
            appendLog("final barline: no measure found for block at tick=" + blockStart + "\n");
            return;
        }
        var bl = measure.lastSegment.elementAt(staffIdx * 4);
        if (!bl || bl.type !== Element.BAR_LINE) {
            appendLog("final barline: no barline element at end of block at tick=" + blockStart +
                " (segmentType=" + measure.lastSegment.segmentType + ")\n");
            return;
        }
        appendLog("final barline: block tick=" + blockStart + " type before=" + bl.barlineType + "\n");
        curScore.startCmd();
        bl.barlineType = 32;
        curScore.endCmd();
        appendLog("final barline: type after=" + bl.barlineType + "\n");
    }

    function setLineBreakAtBlockEnd(staffIdx, blockStart, blockEnd, numMeasures) {
        var cursor = curScore.newCursor();
        cursor.staffIdx = staffIdx;
        cursor.voice = 0;
        cursor.rewind(0);
        cursor.rewindToTick(blockStart);
        for (var m = 0; m < numMeasures - 1; m++) {
            if (!cursor.nextMeasure()) break;
        }
        if (cursor.measure) {
            appendLog("lineBreak: selecting measure no=" + cursor.measure.no +
                " tick=" + cursor.tick + " lineBreak-before=" + cursor.measure.lineBreak + "\n");
            var selOk = curScore.selection.selectRange(cursor.tick, blockEnd, staffIdx, staffIdx + 1);
            var selStart = curScore.selection.startSegment ? curScore.selection.startSegment.tick : "none";
            var selEnd = curScore.selection.endSegment ? curScore.selection.endSegment.tick : "none";
            appendLog("  selectRange returned=" + selOk + " isRange=" + curScore.selection.isRange +
                " selStart=" + selStart + " selEnd=" + selEnd + "\n");
            curScore.startCmd();
            cmd("system-break");
            curScore.endCmd();
            appendLog("lineBreak: measure no=" + cursor.measure.no +
                " lineBreak-after=" + cursor.measure.lineBreak + "\n");
            } else {
            appendLog("lineBreak: no measure found\n");
        }
    }    

    function clearTupletsInRange(staffIdx, startTick, endTick) {
        var removed = 0;
        var lastTick = -1;
        for (var pass = 0; pass < 20; pass++) {
            var cursor = curScore.newCursor();
            cursor.rewind(0);
            cursor.staffIdx = staffIdx;
            cursor.voice = 0;
            cursor.rewindToTick(startTick);
            var target = null;
            var targetTick = 0;
            var guard = 0;
            while (cursor.segment && cursor.tick < endTick && guard < 1000) {
                var el = cursor.element;
                if (el && el.tuplet) {
                    target = el.tuplet;
                    targetTick = cursor.tick;
                    break;
                }
                cursor.next();
                guard++;
            }
            if (!target) {
                var cursorB = curScore.newCursor();
                cursorB.rewind(0);
                cursorB.staffIdx = staffIdx;
                cursorB.voice = 1;
                cursorB.rewindToTick(startTick);
                var guardB = 0;
                while (cursorB.segment && cursorB.tick < endTick && guardB < 1000) {
                    var elB = cursorB.element;
                    if (elB && elB.tuplet) {
                        target = elB.tuplet;
                        targetTick = cursorB.tick;
                        break;
                    }
                    cursorB.next();
                    guardB++;
                }
            }
            if (!target) break;
            if (targetTick === lastTick) {
                appendLog("  tuplet at tick=" + targetTick + " is still there after removal attempt; stopping\n");
                break;
            }
            lastTick = targetTick;
            appendLog("  clearing leftover tuplet at tick=" + targetTick +
                " (" + target.actualNotes + ":" + target.normalNotes + ")\n");
            var ok = false;
            try {
                curScore.startCmd();
                curScore.removeElement(target);
                curScore.endCmd();
                ok = true;
                appendLog("    removeElement succeeded\n");
            } catch (err1) {
                appendLog("    removeElement failed: " + err1 + "\n");
                try { curScore.endCmd(); } catch (err1b) { }
            }
            if (!ok) {
                try {
                    curScore.selection.clear();
                    var rangeOk = curScore.selection.selectRange(startTick, endTick, staffIdx, staffIdx + 1);
                    appendLog("    selectRange(" + startTick + "," + endTick + ") returned=" + rangeOk + "\n");
                    appendLog("    before delete: isRange=" + curScore.selection.isRange +
                        " elements=" + curScore.selection.elements.length + "\n");
                    curScore.startCmd();
                    cmd("delete");
                    curScore.endCmd();
                    ok = true;
                    appendLog("    select + delete succeeded\n");
                } catch (err2) {
                    appendLog("    select + delete failed: " + err2 + "\n");
                    try { curScore.endCmd(); } catch (err2b) { }
                }
            }
            if (!ok) break;
            removed++;
        }
        try { curScore.selection.clear(); } catch (err3) { }
        appendLog("  cleared " + removed + " leftover tuplet(s) in block starting tick=" + startTick + "\n");
    }

    function decomposeDuration(lengthTicks) {
        var candidates = [1920, 1440, 960, 720, 480, 360, 240, 180, 120, 90, 60];
        var result = [];
        var remaining = lengthTicks;
        for (var i = 0; i < candidates.length; i++) {
            while (remaining >= candidates[i]) {
                result.push(candidates[i]);
                remaining -= candidates[i];
            }
        }
        return result;
    }

    function writeGrooveToStaff(events, staffIdx, startTick, totalTicks, boundaries, voiceIdx, groupStarts) {
        var slotMap = {};
        var groupMap = {};
        for (var e = 0; e < events.length; e++) {
            slotMap[events[e].pos] = events[e];
            if (events[e].tupletGroupId) {
                if (!groupMap[events[e].tupletGroupId]) groupMap[events[e].tupletGroupId] = [];
                groupMap[events[e].tupletGroupId].push(events[e]);
            }
        }
        var cursor = curScore.newCursor();
        cursor.staffIdx = staffIdx;
        cursor.voice = 0;
        cursor.rewind(0);
        if (startTick > 0) {
            cursor.rewindToTick(startTick);
        }
        cursor.voice = voiceIdx;

        var pos = 0;
        var guard = 0;
        while (pos < totalTicks && guard < 500) {
            var ev = slotMap[pos];
            if (ev && ev.tupletNum) {
                var groupEvents = groupMap[ev.tupletGroupId] || [ev];
                if (groupEvents.length === ev.tupletNum) {
                    var groupStart = groupEvents[0].pos;
                    var groupEnd = groupEvents[groupEvents.length - 1].pos + groupEvents[groupEvents.length - 1].lengthTicks;
                    var totalSpan = groupEnd - groupStart;
                    var totalFrac = fractionFor(totalSpan);
                    appendLog("  writing tuplet group id=" + ev.tupletGroupId + " at pos=" + pos + " ratio=" + ev.tupletNum + ":" + ev.tupletDen +
                        " totalSpan=" + totalSpan + " totalFrac=" + totalFrac.num + "/" + totalFrac.den + "\n");
                    cursor.addTuplet(fraction(ev.tupletNum, ev.tupletDen), fraction(totalFrac.num, totalFrac.den));
                    for (var g = 0; g < groupEvents.length; g++) {
                        var gev = groupEvents[g];
                        var nomTicks = Math.round(gev.lengthTicks * ev.tupletNum / ev.tupletDen);
                        var gfrac = fractionFor(nomTicks);
                        cursor.rewindToTick(startTick + gev.pos);
                        cursor.setDuration(gfrac.num, gfrac.den);
                        if (gev.isRest) {
                            cursor.addRest();
                            continue;
                        }
                        cursor.addNote(gev.pitches[0]);
                        cursor.rewindToTick(startTick + gev.pos);
                        var gchord = cursor.element;
                        appendLog("    tuplet member pos=" + gev.pos + " pitches=" + gev.pitches.length +
                            " notes on chord=" + (gchord && gchord.notes ? gchord.notes.length : "none") + "\n");
                        if (gchord && gchord.notes && gchord.notes.length > 0) {
                            gchord.notes[0].headGroup = gev.headGroups[0];
                            for (var gp = 1; gp < gev.pitches.length; gp++) {
                                var gextra = newElement(Element.NOTE);
                                gextra.pitch = gev.pitches[gp];
                                gextra.headGroup = gev.headGroups[gp];
                                gchord.add(gextra);
                            }
                        }
                    }
                    pos = groupEnd;
                    if (pos < totalTicks) {
                        cursor.rewindToTick(startTick + pos);
                    }
                    guard++;
                    continue;
                } else {
                    appendLog("  WARNING: incomplete tuplet group id=" + ev.tupletGroupId + " at pos=" + pos +
                        " (found " + groupEvents.length + " of " + ev.tupletNum + " expected notes) — writing as plain notes\n");
                }
            }
            if (ev) {
                var frac = fractionFor(ev.lengthTicks);
                cursor.setDuration(frac.num, frac.den);
                cursor.addNote(ev.pitches[0]);
                cursor.rewindToTick(startTick + pos);
                var chord = cursor.element;
                  chord.notes[0].headGroup = ev.headGroups[0];
                for (var p = 1; p < ev.pitches.length; p++) {
                    var extra = newElement(Element.NOTE);
                    extra.pitch = ev.pitches[p];
                    extra.headGroup = ev.headGroups[p];
                    chord.add(extra);
                }
                pos += ev.lengthTicks;
                if (pos < totalTicks) {
                    cursor.rewindToTick(startTick + pos);
                }
            } else {
                var nextStop = totalTicks;
                for (var b = 0; b < boundaries.length; b++) {
                    if (boundaries[b] > pos && boundaries[b] < nextStop) {
                        nextStop = boundaries[b];
                    }
                }
                for (var evPos in slotMap) {
                    var evPosNum = parseInt(evPos, 10);
                    if (evPosNum > pos && evPosNum < nextStop) {
                        nextStop = evPosNum;
                    }
                }
                if (groupStarts) {
                    var posIsGroupStart = false;
                    var firstGroupAfter = -1;
                    var lastGroupBefore = -1;
                    for (var gs = 0; gs < groupStarts.length; gs++) {
                        var gv = groupStarts[gs];
                        if (gv === pos) posIsGroupStart = true;
                        if (gv > pos && gv < nextStop) {
                            if (firstGroupAfter === -1 || gv < firstGroupAfter) firstGroupAfter = gv;
                            if (gv > lastGroupBefore) lastGroupBefore = gv;
                        }
                    }
                    if (firstGroupAfter !== -1) {
                        nextStop = posIsGroupStart ? lastGroupBefore : firstGroupAfter;
                    }
                }
                var runLength = nextStop - pos;
                var chunks = decomposeDuration(runLength);
                for (var c = 0; c < chunks.length; c++) {
                    var rfrac = fractionFor(chunks[c]);
                    cursor.setDuration(rfrac.num, rfrac.den);
                    cursor.addRest();
                }
                pos = nextStop;
            }
            guard++;
        }
    }

    function runDisplacement() {
        outFile.write("Starting full run.\n");
        appendLog("spatium before=" + curScore.style.value("spatium") + "\n");
        try {
            appendLog("page style before: width=" + curScore.style.value("pageWidth") +
                " oddLeft=" + curScore.style.value("pageOddLeftMargin") +
                " printable=" + curScore.style.value("pagePrintableWidth") +
                " twosided=" + curScore.style.value("pageTwosided") + "\n");
        } catch (errPageLog) {
            appendLog("could not read page style: " + errPageLog + "\n");
        }
        curScore.startCmd();
        curScore.style.setValue("lastSystemFillLimit", 0);
        curScore.style.setValue("enableVerticalSpread", false);
        curScore.style.setValue("minSystemDistance", systemDistanceSp);
        curScore.style.setValue("maxSystemDistance", systemDistanceSp);
        try {
            curScore.style.setValue("genCourtesyTimesig", false);
        } catch (errCourtesy) {
            appendLog("could not turn off courtesy time signatures: " + errCourtesy + "\n");
        }
        try {
            curScore.style.setValue("enableIndentationOnFirstSystem", false);
        } catch (errIndent) {
            appendLog("could not set first system indent: " + errIndent + "\n");
        }
        try {
            curScore.style.setValue("spatium", staffSpaceInches * 1200);
        } catch (errSp) {
            appendLog("could not set spatium: " + errSp + "\n");
        }
        if (narrowPage) {
            try {
                var rightMargin = Math.min(rightMarginInches, windowPageWidth - windowLeftMargin - 2.0);
                curScore.style.setValue("pageTwosided", false);
                curScore.style.setValue("pagePrintableWidth", windowPageWidth - windowLeftMargin - rightMargin);
                appendLog("narrow page: right margin=" + rightMargin +
                    " printable now=" + curScore.style.value("pagePrintableWidth") +
                    " twosided now=" + curScore.style.value("pageTwosided") + "\n");
            } catch (errPage2) {
                appendLog("could not set page margins: " + errPage2 + "\n");
            }
        }
        curScore.endCmd();
        appendLog("lastSystemFillLimit now=" + curScore.style.value("lastSystemFillLimit") +
            " enableVerticalSpread now=" + curScore.style.value("enableVerticalSpread") +
            " minSystemDistance now=" + curScore.style.value("minSystemDistance") +
            " maxSystemDistance now=" + curScore.style.value("maxSystemDistance") +
            " spatium now=" + curScore.style.value("spatium") +
            " indentFirstSystem now=" + curScore.style.value("enableIndentationOnFirstSystem") + "\n");

        var range = getSelectionRange();
        var totalTicks = range.endTick - range.startTick;
        appendLog("range: start=" + range.startTick + " end=" + range.endTick + " staff=" + range.staffIdx + "\n");

        var boundaries = getMeasureBoundaries(range.startTick, range.endTick, range.staffIdx);
        var tsCursor = curScore.newCursor();
        tsCursor.rewind(0);
        tsCursor.staffIdx = range.staffIdx;
        tsCursor.voice = 0;
        tsCursor.rewindToTick(range.startTick);
        var isEighthMeter = (tsCursor.measure && tsCursor.measure.timesigActual.denominator === 8);
        pairQuarterBeats = !!(tsCursor.measure && tsCursor.measure.timesigActual.denominator === 4 &&
            tsCursor.measure.timesigActual.numerator > 3);
        var displaceV1 = (displacedVoices === 1 || displacedVoices === 3);
        var displaceV2 = (displacedVoices === 2 || displacedVoices === 3);
        var finest1 = detectFinestSubdivision(range.startTick, range.endTick, range.staffIdx, 0);
        var finest2 = detectFinestSubdivision(range.startTick, range.endTick, range.staffIdx, 1);
        hitDurationTicks = finest1;
        if (displaceV2) hitDurationTicks = Math.min(finest1, finest2);
        appendLog("detected hitDurationTicks=" + hitDurationTicks + "\n");
        var events = readGroove(range.startTick, range.endTick, range.staffIdx, 0, false);
        var events2 = readGroove(range.startTick, range.endTick, range.staffIdx, 1, false);
        appendLog("voice 2 events=" + events2.length + "\n");
        var anyTuplet = false;
        for (var ai = 0; ai < events.length; ai++) { if (events[ai].tupletGroupId) anyTuplet = true; }
        for (var aj = 0; aj < events2.length; aj++) { if (events2[aj].tupletGroupId) anyTuplet = true; }

        var guardEvents = [];
        if (displaceV1) guardEvents = guardEvents.concat(events);
        if (displaceV2) {
            for (var gi = 0; gi < events2.length; gi++) {
                var ge = events2[gi];
                guardEvents.push({ pos: ge.pos, lengthTicks: ge.lengthTicks, tupletNum: ge.tupletNum,
                    tupletDen: ge.tupletDen, tupletGroupId: ge.tupletGroupId ? ge.tupletGroupId + 1000 : 0 });
            }
        }
        var tupletSpans = {};
        for (var ti = 0; ti < guardEvents.length; ti++) {
            var tev = guardEvents[ti];
            if (!tev.tupletGroupId) continue;
            var tEnd = tev.pos + tev.lengthTicks;
            appendLog("  tuplet note: pos=" + tev.pos + " len=" + tev.lengthTicks +
                " group=" + tev.tupletGroupId + " ratio=" + tev.tupletNum + ":" + tev.tupletDen + "\n");
            if (!tupletSpans[tev.tupletGroupId]) {
                tupletSpans[tev.tupletGroupId] = { start: tev.pos, end: tEnd };
            } else if (tEnd > tupletSpans[tev.tupletGroupId].end) {
                tupletSpans[tev.tupletGroupId].end = tEnd;
            }
        }
        var longestTupletSpan = 0;
        for (var tg in tupletSpans) {
            var tspan = tupletSpans[tg].end - tupletSpans[tg].start;
            appendLog("  tuplet group id=" + tg + " start=" + tupletSpans[tg].start +
                " end=" + tupletSpans[tg].end + " span=" + tspan + "\n");
            if (tspan > longestTupletSpan) longestTupletSpan = tspan;
        }
        var perIterationShift = Math.abs(displacementStepCount * displacementUnitTicks);
        if (longestTupletSpan > 0 && perIterationShift % longestTupletSpan !== 0) {
            appendLog("ERROR: displacement per iteration (" + perIterationShift +
                " ticks) must be a whole multiple of the longest tuplet span in this groove (" +
                longestTupletSpan + " ticks). Aborting.\n");
            return;
        }
        var unitSlots = totalTicks / displacementUnitTicks;
        var cycleGcd = gcd(perIterationShift, totalTicks);
        var fullCycle = totalTicks / cycleGcd;
        var maxIterations = fullCycle - 1;
        var iterationsToRun = (displacementIterationCount > 0)
            ? Math.min(displacementIterationCount, maxIterations)
            : maxIterations;
        appendLog("unitSlots=" + unitSlots + " fullCycle=" + fullCycle +
            " maxIterations=" + maxIterations + " iterationsToRun=" + iterationsToRun +
            " events=" + events.length + "\n");

        var beatGroups = getBeatGroups(range.startTick, range.endTick);
        var downbeats = getDownbeatStarts(range.startTick, range.endTick);

        function blockHasInvalidTuplet(blockEvents) {
            var groups = {};
            for (var bi = 0; bi < blockEvents.length; bi++) {
                var bev = blockEvents[bi];
                if (!bev.tupletGroupId) continue;
                if (!groups[bev.tupletGroupId]) groups[bev.tupletGroupId] = [];
                groups[bev.tupletGroupId].push(bev);
            }
            for (var gid in groups) {
                var gEvents = groups[gid];
                if (gEvents.length !== gEvents[0].tupletNum) return true;
                var start = gEvents[0].pos;
                var end = gEvents[gEvents.length - 1].pos + gEvents[gEvents.length - 1].lengthTicks;
                var span = end - start;
                var frac = fractionFor(span);
                var den = frac.den;
                while (den % 2 === 0) { den /= 2; }
                if (den !== 1) return true;
            }
            return false;
        }
        var beatGroupsForRotation = getBeatGroups(range.startTick, range.endTick);
        var beatGroupStarts = [];
        for (var bgIdx = 0; bgIdx < beatGroupsForRotation.length; bgIdx++) {
            beatGroupStarts.push(beatGroupsForRotation[bgIdx].start);
        }
        var shiftPerIteration = displacementDirection * displacementStepCount * displacementUnitTicks;
        var numMeasures = boundaries.length - 1;

        curScore.startCmd();
        curScore.appendMeasures(numMeasures * iterationsToRun);
        curScore.endCmd();

        var blockStart = range.endTick;
        var blockStarts = [];
        for (var i = 0; i < iterationsToRun; i++) {
            var k2 = i + 1;

            var blockEnd = blockStart + totalTicks;

            seedRangeFromOriginal(range.staffIdx, range.startTick, range.endTick, blockStart, i === iterationsToRun - 1);
            var seedCheck = readGroove(blockStart, blockEnd, range.staffIdx, 1, false);
            appendLog("seed check block " + i + ": voice 2 notes in copy=" + seedCheck.length + " (original " + events2.length + ")\n");

            var rotated = displaceV1 ? rotateGroove(events, k2 * shiftPerIteration, totalTicks, boundaries, beatGroupStarts) : events;
            if (displaceV1) rotated = mergeShortRestsIntoNotes(rotated, totalTicks, downbeats, boundaries);
            if (displaceV1 && isEighthMeter) rotated = shapeOffPulseNotes(rotated, totalTicks, beatGroupStarts, boundaries);
            if (displaceV1 && isEighthMeter) rotated = capNotesFollowedInGroup(rotated, totalTicks, beatGroupStarts, boundaries);
            var rotated2 = displaceV2 ? rotateGroove(events2, k2 * shiftPerIteration, totalTicks, boundaries, beatGroupStarts) : events2;
            if (displaceV2) rotated2 = extendNotesToNextBeat(rotated2, totalTicks, beatGroupStarts, boundaries);
            if (displaceV2 && isEighthMeter) rotated2 = shapeOffPulseNotes(rotated2, totalTicks, beatGroupStarts, boundaries);
            if (i === 0) {
                appendLog("voice 2 ORIGINAL: " + events2.map(function(ev) { return "(pos=" + ev.pos + ",len=" + ev.lengthTicks + ")"; }).join(" ") + "\n");
            }
            appendLog("voice 2 events block " + i + ": " + rotated2.map(function(ev) { return "(pos=" + ev.pos + ",len=" + ev.lengthTicks + ")"; }).join(" ") + "\n");
            var eventDump = rotated.map(function(ev) { return "(pos=" + ev.pos + ",len=" + ev.lengthTicks + ")"; }).join(" ");
            appendLog("rotated events block " + i + ": " + eventDump + "\n");

            if (blockHasInvalidTuplet(rotated) || blockHasInvalidTuplet(rotated2)) {
                appendLog("  SKIPPING iteration " + i + " (shift=" + k2 + "): a tuplet group would be split or corrupted by a boundary; leaving this block as the unmodified original\n");
            } else {
                clearTupletsInRange(range.staffIdx, blockStart, blockEnd);
                if (rotated2.length > 0 && (displaceV2 || anyTuplet)) {
                    curScore.startCmd();
                    writeGrooveToStaff(rotated2, range.staffIdx, blockStart, totalTicks, boundaries, 1, isEighthMeter ? beatGroupStarts : null);
                    curScore.endCmd();
                }
                curScore.startCmd();
                writeGrooveToStaff(rotated, range.staffIdx, blockStart, totalTicks, boundaries, 0, isEighthMeter ? beatGroupStarts : null);
                curScore.endCmd();
                curScore.startCmd();
                var blockBeatGroups = mergeBeatGroupsForBlock(beatGroups, rotated, boundaries);
                applyCompoundBeaming(range.staffIdx, blockStart, blockEnd, blockBeatGroups, 0);
                if (displaceV2) {
                    var blockBeatGroups2 = mergeBeatGroupsForBlock(beatGroups, rotated2, boundaries);
                    applyCompoundBeaming(range.staffIdx, blockStart, blockEnd, blockBeatGroups2, 1);
                }
                curScore.endCmd();

                curScore.startCmd();
                applyTupletBeaming(rotated, range.staffIdx, blockStart, 0);
                if (displaceV2) {
                    applyTupletBeaming(rotated2, range.staffIdx, blockStart, 1);
                } else if (anyTuplet) {
                    restoreBeamModes(events2, range.staffIdx, blockStart, 1);
                }
                curScore.endCmd();
            }

            blockStarts.push(blockStart);

            appendLog("wrote block " + i + " shift=" + k2 + " events=" + rotated.length + "\n");

            blockStart = blockEnd;
        }

        setLineBreakAtBlockEnd(range.staffIdx, range.startTick, range.endTick, numMeasures);
        for (var bs = 0; bs < blockStarts.length; bs++) {
            setLineBreakAtBlockEnd(range.staffIdx, blockStarts[bs], blockStarts[bs] + totalTicks, numMeasures);
        }

        if (tsCursor.measure) {
            var sigFraction = tsCursor.measure.timesigActual;
            addTimeSigToBlocks(range.staffIdx, blockStarts, sigFraction.numerator, sigFraction.denominator);
        }
        setFinalBarlineAtBlockEnd(range.staffIdx, range.startTick, numMeasures);
        for (var fb = 0; fb < blockStarts.length; fb++) {
            setFinalBarlineAtBlockEnd(range.staffIdx, blockStarts[fb], numMeasures);
        }
        if (blockStarts.length > 0) {
            var lastStart = blockStarts[blockStarts.length - 1];
            var lastStart = blockStarts[blockStarts.length - 1];
            var finalCheck = readGroove(lastStart, lastStart + totalTicks, range.staffIdx, 1, false);
            appendLog("final check: voice 2 notes in last block=" + finalCheck.length + "\n");
        }
        appendLog("Done.\n");
        Qt.quit();
    }

    Timer {
        id: runTimer
        interval: 500
        repeat: false
        onTriggered: runDisplacement()
    }

    Window {
        id: settingsWindow
        width: 360
        height: mainColumn.implicitHeight + 32
        title: "Music Displacement Tool"

        function restoreDefaults() {
            chosenVoices = windowHasVoice2 ? 3 : 1
            chosenDirection = 1
            fwdRadio.checked = true
            chosenUnit = 240
            unit8Radio.checked = true
            stepBox.value = stepBox.from
            chosenAllIterations = true
            allIterRadio.checked = true
            iterBox.value = 1
            advancedBox.checked = false
            sysField.text = "" + systemDistanceSp
            spField.text = "" + staffSpaceInches
            narrowBox.checked = false
            marginSlider.value = Math.min(4.25, marginSlider.to)
        }

        property int maxSteps: (windowTotalTicks > 0) ? Math.ceil(windowTotalTicks / chosenUnit) - 1 : 0
        property int maxIterations: (windowTotalTicks > 0) ? windowTotalTicks / gcd(chosenUnit * stepBox.value, windowTotalTicks) - 1 : 0
        property int activeSpan: (chosenVoices === 1) ? windowTuplet1 : ((chosenVoices === 2) ? windowTuplet2 : Math.max(windowTuplet1, windowTuplet2))
        property int minStep: (activeSpan > 0) ? activeSpan / gcd(activeSpan, chosenUnit) : 1
        property int maxAllowedStep: Math.floor(maxSteps / minStep) * minStep

        Column {
            id: mainColumn
            anchors.fill: parent
            anchors.margins: 16
            spacing: 8

            Text { text: "Voices to displace" }
            Column {
                RadioButton {
                    text: "Both voices"
                    enabled: windowHasVoice2
                    checked: chosenVoices === 3
                    onClicked: chosenVoices = 3
                }
                RadioButton {
                    text: "Voice 1 only"
                    checked: chosenVoices === 1
                    onClicked: chosenVoices = 1
                }
                RadioButton {
                    text: "Voice 2 only"
                    enabled: windowHasVoice2
                    checked: chosenVoices === 2
                    onClicked: chosenVoices = 2
                }
                Text {
                    color: "red"
                    width: 328
                    wrapMode: Text.WordWrap
                    visible: !windowHasVoice2
                    text: "This score has no voice 2, so only voice 1 can be displaced."
                }
            }

            Text { text: "Displace by" }
            RadioButton {
                text: "Quarter note"
                onClicked: chosenUnit = 480
            }
            RadioButton {
                id: unit8Radio
                text: "8th note"
                checked: true
                onClicked: chosenUnit = 240
            }
            RadioButton {
                text: "16th note"
                onClicked: chosenUnit = 120
            }

            Text { text: "Direction" }
            Column {
                RadioButton {
                    id: fwdRadio
                    text: "Forward"
                    checked: true
                    onClicked: chosenDirection = 1
                }
                RadioButton {
                    text: "Backward"
                    onClicked: chosenDirection = -1
                }
            }

            Text {
                text: (settingsWindow.minStep === 1)
                    ? "Number of notes to displace by (1 to " + settingsWindow.maxSteps + ")"
                    : "Number of notes to displace by (multiples of " + settingsWindow.minStep + ", up to " + settingsWindow.maxAllowedStep + ")"
            }
            Text {
                color: "red"
                wrapMode: Text.WordWrap
                width: parent.width
                visible: settingsWindow.minStep > 1
                text: (settingsWindow.maxSteps >= settingsWindow.minStep)
                    ? "A tuplet in the displaced voice limits the step count: each iteration must move by a whole multiple of the tuplet's length."
                    : "No step count works with these settings. Try a longer note value or a different voice."
            }
            Row {
                spacing: 8
                Slider {
                    id: stepBox
                    width: 260
                    from: settingsWindow.minStep
                    to: Math.max(settingsWindow.minStep, Math.floor(settingsWindow.maxSteps / settingsWindow.minStep) * settingsWindow.minStep)
                    stepSize: settingsWindow.minStep
                    snapMode: Slider.SnapAlways
                    value: 1
                    onFromChanged: value = from
                }
                Text {
                    text: stepBox.value
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Text { text: "Number of displacements to write (maximum " + settingsWindow.maxIterations + ")" }
            Column {
                RadioButton {
                    id: allIterRadio
                    text: "All (full cycle)"
                    checked: true
                    onClicked: chosenAllIterations = true
                }
                RadioButton {
                    text: "Specific number"
                    onClicked: chosenAllIterations = false
                }
            }
            Row {
                spacing: 8
                enabled: !chosenAllIterations
                Slider {
                    id: iterBox
                    width: 260
                    from: 1
                    to: Math.max(1, settingsWindow.maxIterations)
                    stepSize: 1
                    snapMode: Slider.SnapAlways
                    value: 1
                }
                Text {
                    text: iterBox.value
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            CheckBox {
                id: advancedBox
                text: "Advanced options"
            }
            Column {
                visible: advancedBox.checked
                spacing: 4
                Text { text: "Vertical distance between systems (5 to 40)" }
                TextField {
                    id: sysField
                    text: "" + systemDistanceSp
                    validator: DoubleValidator { bottom: 5; top: 40; decimals: 1 }
                }
                Text {
                    visible: Math.abs(parseFloat(sysField.text) - defaultSystemDistance) > 0.0001
                    width: 328
                    wrapMode: Text.WordWrap
                    color: "blue"
                    text: "This setting creates a larger or smaller gap between systems."
                }
                Text { text: "Staff size, in inches (0.03 to 0.12)" }
                TextField {
                    id: spField
                    text: "" + staffSpaceInches
                    validator: DoubleValidator { bottom: 0.03; top: 0.12; decimals: 3 }
                }
                Text {
                    visible: Math.abs(parseFloat(spField.text) - defaultStaffSpace) > 0.0000001
                    width: 328
                    wrapMode: Text.WordWrap
                    color: "blue"
                    text: "This setting shrinks or grows the size of the staves. A smaller setting allows for more measures to be added to a system but the notation will appear smaller."
                }
                CheckBox {
                    id: narrowBox
                    text: "Shorten Systems"
                }
                Row {
                    spacing: 8
                    visible: narrowBox.checked
                    Slider {
                        id: marginSlider
                        width: 220
                        from: 0.25
                        to: Math.max(0.5, windowPageWidth - windowLeftMargin - 2.0)
                        stepSize: 0.05
                        snapMode: Slider.SnapAlways
                        value: Math.min(4.25, to)
                    }
                    Text {
                        text: marginSlider.value.toFixed(2) + " in"
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
                Text {
                    visible: narrowBox.checked
                    width: 328
                    wrapMode: Text.WordWrap
                    color: "blue"
                    text: "This setting disables the Two Sided setting under the Format>Page settings menu. The slider value determines how far across the page a system will be displayed from left to right. Lower values equal longer systems, higher values equal shorter systems."
                }
            }

            Row {
                spacing: 8
                Button {
                    text: "Restore defaults"
                    onClicked: settingsWindow.restoreDefaults()
                }
                Button {
                    text: "Cancel"
                    onClicked: {
                        settingsWindow.close()
                        Qt.quit()
                    }
                }
            }

            Button {
                text: "Run"
                enabled: settingsWindow.maxSteps >= settingsWindow.minStep && sysField.acceptableInput && spField.acceptableInput
                onClicked: {
                    displacedVoices = chosenVoices
                    displacementDirection = chosenDirection
                    displacementIterationCount = chosenAllIterations ? -1 : iterBox.value
                    systemDistanceSp = parseFloat(sysField.text)
                    staffSpaceInches = parseFloat(spField.text)
                    narrowPage = narrowBox.checked
                    rightMarginInches = marginSlider.value
                    displacementUnitTicks = chosenUnit
                    displacementStepCount = stepBox.value
                    settingsWindow.close()
                    runTimer.start()
                }
            }
        }
    }
}    