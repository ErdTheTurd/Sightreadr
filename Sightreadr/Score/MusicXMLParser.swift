import Foundation

/// Errors thrown while parsing MusicXML.
nonisolated enum MusicXMLParseError: Error, LocalizedError, Sendable {
    case invalidData
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .invalidData:
            return "MusicXML data is empty or not valid UTF-8."
        case .malformed(let detail):
            return "Malformed MusicXML: \(detail)"
        }
    }
}

/// Parses score-partwise MusicXML into a `Score` (first part only).
nonisolated final class MusicXMLParser: NSObject, XMLParserDelegate, @unchecked Sendable {

    // MARK: - Public API

    static func parse(data: Data) throws -> Score {
        let parser = MusicXMLParser()
        return try parser.parseData(data)
    }

    static func parse(url: URL) throws -> Score {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw MusicXMLParseError.malformed("Could not read file: \(error.localizedDescription)")
        }
        return try parse(data: data)
    }

    static func parse(string: String) throws -> Score {
        guard let data = string.data(using: .utf8) else {
            throw MusicXMLParseError.invalidData
        }
        return try parse(data: data)
    }

    // MARK: - Parse state

    private var title = ""
    private var composer = ""
    private var divisions = 1
    private var staffCount = 1
    private var tempoBPM: Double = 120

    private var currentKey = KeySignature()
    private var currentTime = TimeSignature()
    private var currentClefs: [Int: Clef] = [1: Clef()]

    private var measures: [Measure] = []
    private var notes: [NoteEvent] = []

    /// Absolute beat cursor for the current voice timeline within the measure.
    private var cursorBeats: Double = 0
    /// Absolute beat at the start of the current measure.
    private var measureStartBeat: Double = 0
    /// Highest cursor position reached in the current measure (for measure length).
    private var measureMaxBeat: Double = 0
    /// Onset of the most recently advanced (non-chord) note — chords share this.
    private var lastNoteOnset: Double = 0

    private var inFirstPart = false
    private var partIndex = 0
    private var sawPartwise = false

    private var textBuffer = ""

    // Creator / identification
    private var creatorType = ""

    // Note-building state
    private var buildingNote = false
    private var noteIsRest = false
    private var noteIsChord = false
    private var noteDurationDivisions = 0
    private var noteType: NoteType = .quarter
    private var noteDots = 0
    private var noteStaff = 1
    private var noteVoice = 1
    private var noteTieStart = false
    private var noteTieStop = false
    private var pitchStep: PitchStep?
    private var pitchAlter = 0
    private var pitchOctave = 4
    private var inPitch = false

    // Attributes block
    private var inAttributes = false
    private var inKey = false
    private var inTime = false
    private var inClef = false
    private var clefStaff = 1
    private var clefSign = "G"
    private var clefLine = 2

    /// Last seen `<duration>` text (used by backup/forward).
    private var lastDurationText = ""

    private var parseError: MusicXMLParseError?
    private var resultScore: Score?

    private func parseData(_ data: Data) throws -> Score {
        guard !data.isEmpty else { throw MusicXMLParseError.invalidData }
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = self
        xmlParser.shouldProcessNamespaces = false
        // Avoid network fetches of the MusicXML DTD referenced by <!DOCTYPE>.
        xmlParser.shouldResolveExternalEntities = false
        guard xmlParser.parse() else {
            if let parseError { throw parseError }
            let detail = xmlParser.parserError?.localizedDescription ?? "XML parse failed"
            throw MusicXMLParseError.malformed(detail)
        }
        if let parseError { throw parseError }
        guard let score = resultScore else {
            throw MusicXMLParseError.malformed("No score-partwise content found")
        }
        return score
    }

    private func fail(_ message: String) {
        parseError = .malformed(message)
    }

    // MARK: - XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if parseError != nil { return }
        textBuffer = ""

        switch elementName {
        case "score-partwise":
            sawPartwise = true

        case "creator":
            creatorType = attributeDict["type"] ?? ""

        case "part":
            partIndex += 1
            inFirstPart = (partIndex == 1)

        case "measure":
            guard inFirstPart else { return }
            let number = Int(attributeDict["number"] ?? "") ?? (measures.count + 1)
            cursorBeats = measureStartBeat
            measureMaxBeat = measureStartBeat
            lastNoteOnset = measureStartBeat
            let m = Measure(
                index: measures.count,
                number: number,
                startBeat: measureStartBeat,
                lengthBeats: currentTime.measureLengthBeats,
                attributes: MeasureAttributes(key: currentKey, time: currentTime, clefs: currentClefs)
            )
            measures.append(m)

        case "attributes":
            guard inFirstPart else { return }
            inAttributes = true

        case "key":
            guard inFirstPart, inAttributes else { return }
            inKey = true

        case "time":
            guard inFirstPart, inAttributes else { return }
            inTime = true

        case "clef":
            guard inFirstPart, inAttributes else { return }
            inClef = true
            clefStaff = Int(attributeDict["number"] ?? "1") ?? 1
            clefSign = "G"
            clefLine = 2

        case "note":
            guard inFirstPart else { return }
            buildingNote = true
            noteIsRest = false
            noteIsChord = false
            noteDurationDivisions = 0
            noteType = .quarter
            noteDots = 0
            noteStaff = 1
            noteVoice = 1
            noteTieStart = false
            noteTieStop = false
            pitchStep = nil
            pitchAlter = 0
            pitchOctave = 4
            inPitch = false

        case "pitch":
            guard buildingNote else { return }
            inPitch = true
            pitchAlter = 0

        case "rest":
            guard buildingNote else { return }
            noteIsRest = true

        case "chord":
            guard buildingNote else { return }
            noteIsChord = true

        case "dot":
            guard buildingNote else { return }
            noteDots += 1

        case "tie":
            guard buildingNote else { return }
            let type = attributeDict["type"] ?? ""
            if type == "start" { noteTieStart = true }
            if type == "stop" { noteTieStop = true }

        case "sound":
            if let tempoStr = attributeDict["tempo"], let t = Double(tempoStr), t > 0 {
                tempoBPM = t
            }

        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if parseError != nil { return }
        textBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if parseError != nil { return }
        let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        // Capture duration text before other handlers so backup/forward can use it.
        if elementName == "duration" {
            lastDurationText = text
        }

        switch elementName {
        case "work-title", "movement-title":
            if title.isEmpty, !text.isEmpty {
                title = text
            }

        case "creator":
            if creatorType == "composer", !text.isEmpty {
                composer = text
            }
            creatorType = ""

        case "divisions":
            guard inFirstPart, inAttributes else { break }
            if let d = Int(text), d > 0 {
                divisions = d
            } else {
                fail("Invalid <divisions> value '\(text)'")
            }

        case "staves":
            guard inFirstPart, inAttributes else { break }
            if let s = Int(text), s > 0 {
                staffCount = max(staffCount, s)
            }

        case "fifths":
            guard inKey else { break }
            if let f = Int(text) {
                currentKey.fifths = f
            } else {
                fail("Invalid <fifths> value '\(text)'")
            }

        case "mode":
            guard inKey else { break }
            if !text.isEmpty { currentKey.mode = text }

        case "beats":
            guard inTime else { break }
            if let b = Int(text), b > 0 {
                currentTime.beats = b
            } else {
                fail("Invalid <beats> value '\(text)'")
            }

        case "beat-type":
            guard inTime else { break }
            if let bt = Int(text), bt > 0 {
                currentTime.beatType = bt
            } else {
                fail("Invalid <beat-type> value '\(text)'")
            }

        case "sign":
            guard inClef else { break }
            clefSign = text.isEmpty ? "G" : text

        case "line":
            guard inClef else { break }
            clefLine = Int(text) ?? 2

        case "key":
            inKey = false

        case "time":
            inTime = false

        case "clef":
            if inClef {
                currentClefs[clefStaff] = Clef(sign: clefSign, line: clefLine, staff: clefStaff)
                staffCount = max(staffCount, clefStaff)
            }
            inClef = false

        case "attributes":
            inAttributes = false
            if inFirstPart, !measures.isEmpty {
                let idx = measures.count - 1
                measures[idx].attributes = MeasureAttributes(
                    key: currentKey,
                    time: currentTime,
                    clefs: currentClefs
                )
                measures[idx].lengthBeats = currentTime.measureLengthBeats
            }

        case "step":
            guard inPitch else { break }
            guard let step = PitchStep(rawValue: text.uppercased()) else {
                fail("Invalid pitch step '\(text)'")
                break
            }
            pitchStep = step

        case "alter":
            guard inPitch else { break }
            if let a = Int(text) {
                pitchAlter = max(-2, min(2, a))
            } else if let a = Double(text) {
                pitchAlter = max(-2, min(2, Int(a.rounded())))
            }

        case "octave":
            guard inPitch else { break }
            if let o = Int(text) {
                pitchOctave = o
            } else {
                fail("Invalid octave '\(text)'")
            }

        case "pitch":
            inPitch = false

        case "duration":
            if buildingNote {
                if let d = Int(text), d >= 0 {
                    noteDurationDivisions = d
                } else {
                    fail("Invalid note <duration> '\(text)'")
                }
            }

        case "type":
            guard buildingNote else { break }
            if let t = NoteType.from(musicXMLType: text) {
                noteType = t
            }

        case "staff":
            guard buildingNote else { break }
            noteStaff = Int(text) ?? 1
            staffCount = max(staffCount, noteStaff)

        case "voice":
            guard buildingNote else { break }
            noteVoice = Int(text) ?? 1

        case "backup":
            guard inFirstPart else { break }
            applyBackupOrForward(isBackup: true, durationText: lastDurationText)

        case "forward":
            guard inFirstPart else { break }
            applyBackupOrForward(isBackup: false, durationText: lastDurationText)

        case "note":
            guard inFirstPart, buildingNote else { break }
            finishNote()
            buildingNote = false

        case "measure":
            guard inFirstPart else { break }
            finishMeasure()

        case "part":
            inFirstPart = false

        case "score-partwise":
            finishScore()

        default:
            break
        }

        textBuffer = ""
    }

    private func divisionsToBeats(_ divs: Int) -> Double {
        Double(divs) / Double(divisions)
    }

    private func applyBackupOrForward(isBackup: Bool, durationText: String) {
        guard let d = Int(durationText), d >= 0 else {
            fail("Invalid \(isBackup ? "backup" : "forward") duration '\(durationText)'")
            return
        }
        let beats = divisionsToBeats(d)
        if isBackup {
            cursorBeats -= beats
        } else {
            cursorBeats += beats
        }
        measureMaxBeat = max(measureMaxBeat, cursorBeats)
    }

    private func finishNote() {
        let durationBeats = divisionsToBeats(noteDurationDivisions)

        let onset: Double
        if noteIsChord {
            onset = lastNoteOnset
        } else {
            onset = cursorBeats
            lastNoteOnset = onset
            cursorBeats += durationBeats
            measureMaxBeat = max(measureMaxBeat, cursorBeats)
        }

        var pitch: Pitch? = nil
        if !noteIsRest {
            guard let step = pitchStep else {
                fail("Note missing <pitch><step> in measure \(measures.last?.number ?? -1)")
                return
            }
            pitch = Pitch(step: step, alter: pitchAlter, octave: pitchOctave)
        }

        let event = NoteEvent(
            id: notes.count,
            staff: noteStaff,
            voice: noteVoice,
            pitch: pitch,
            type: noteType,
            dots: noteDots,
            tieStart: noteTieStart,
            tieStop: noteTieStop,
            isChord: noteIsChord,
            onsetBeats: onset,
            durationBeats: durationBeats,
            measureIndex: max(0, measures.count - 1)
        )
        notes.append(event)
    }

    private func finishMeasure() {
        guard !measures.isEmpty else { return }
        let idx = measures.count - 1
        let expected = measures[idx].attributes.time.measureLengthBeats
        let length = expected > 0 ? expected : max(expected, measureMaxBeat - measureStartBeat)
        measures[idx].lengthBeats = length
        measures[idx].startBeat = measureStartBeat
        measureStartBeat += length
    }

    private func finishScore() {
        if !sawPartwise {
            fail("Expected score-partwise root")
            return
        }
        if measures.isEmpty {
            fail("No measures found in first part")
            return
        }
        resultScore = Score(
            title: title.isEmpty ? "Untitled" : title,
            composer: composer,
            staffCount: staffCount,
            measures: measures,
            notes: notes,
            tempoBPM: tempoBPM
        )
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if self.parseError == nil {
            self.parseError = .malformed(parseError.localizedDescription)
        }
    }
}
