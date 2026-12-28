import Foundation

/// Music exposes three different IDs. The object ID is only meaningful in its
/// container, while database IDs and persistent IDs can span playlists.
enum AppleMusicScript {
    static func identifier(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value != "missing value", !value.allSatisfy({ $0 == "0" }) else { return nil }
        return value
    }

    static func number(_ raw: String?) -> String? {
        guard let value = identifier(raw), SpotifyBridge.isArtworkTrackID(value) else { return nil }
        return value
    }

    static func objectID(_ id: String) -> String? {
        guard id.hasPrefix("appleMusic:") else { return nil }
        return number(String(id.dropFirst("appleMusic:".count)))
    }

    static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r") + "\""
    }

    static func read(_ field: String, of target: String, into variable: String) -> String {
        """
        set \(variable) to ""
        try
            set \(variable) to \(field) of \(target) as string
            if \(variable) is "missing value" then set \(variable) to ""
        end try
        """
    }

    static let snapshotFields = [
        ("name", "tName"), ("artist", "tArtist"), ("album", "tAlbum"), ("duration", "tDur"),
        ("id", "tId"), ("persistent ID", "tPID"), ("database ID", "tDB")
    ].map { read($0.0, of: "tr", into: $0.1) }.joined(separator: "\n")

    /// Pin the reference before reading bytes. A stale reference must never supply
    /// artwork for the next song, even when the catalog omits all three IDs.
    static func artwork(_ track: TrackInfo, file: URL) -> String {
        let check: String
        if let pid = identifier(track.appleMusicPersistentID) {
            check = "(persistent ID of tr as string) is \(literal(pid))"
        } else if let db = number(track.appleMusicDatabaseID) {
            check = "(database ID of tr as string) is \(literal(db))"
        } else if let id = objectID(track.id) {
            check = "(id of tr as string) is \(literal(id))"
        } else {
            check = "(name of tr is \(literal(track.title))) and (artist of tr is \(literal(track.artist)))"
        }
        return """
        if application id "com.apple.Music" is not running then return ""
        tell application id "com.apple.Music"
            set tr to current track
            if not (\(check)) then return ""
            set coverData to raw data of artwork 1 of tr
            if coverData is missing value then return ""
        end tell
        set outputFile to open for access POSIX file \(literal(file.path)) with write permission
        try
            write coverData to outputFile starting at 0
            close access outputFile
            return "ok"
        on error
            close access outputFile
            return ""
        end try
        """
    }

    // These are one-based Music indices, including the two endpoints.
    static let window = """
    set startIdx to curIdx - 25
    if startIdx < 1 then set startIdx to 1
    set endIdx to startIdx + 50
    if endIdx > totalCount then
        set endIdx to totalCount
        set startIdx to endIdx - 50
        if startIdx < 1 then set startIdx to 1
    end if
    """

    /// One Apple event per column in the normal case. A failed or shortened
    /// column falls back independently so missing properties cannot shift rows.
    private static func column(_ field: String, _ variable: String) -> String {
        """
        try
            set \(variable) to get \(field) of tracks startIdx thru endIdx of pl
            if (count of \(variable)) is not (endIdx - startIdx + 1) then error
        on error
            set \(variable) to {}
            repeat with k from startIdx to endIdx
                \(read(field, of: "track k of pl", into: "cellValue"))
                set end of \(variable) to cellValue
            end repeat
        end try
        """
    }

    static let playlist = """
    if application id "com.apple.Music" is not running then return ""
    tell application id "com.apple.Music"
        try
            set pl to current playlist
            set totalCount to count of tracks of pl
            if totalCount < 1 then return ""
        on error
            return ""
        end try
        \(read("name", of: "pl", into: "plName"))
        \(read("persistent ID", of: "pl", into: "plPID"))
        \(read("persistent ID", of: "current track", into: "curPID"))
        \(read("database ID", of: "current track", into: "curDB"))
        set curIdx to 0
        try
            set curIdx to (index of current track) as integer
        end try
        if curIdx < 1 or curIdx > totalCount then set curIdx to 0
        if curPID is not "" and curPID is not "0000000000000000" then
            try
                if curIdx > 0 and (persistent ID of track curIdx of pl) is not curPID then set curIdx to 0
            end try
            if curIdx is 0 then
                try
                    set curIdx to (index of (first track of pl whose persistent ID is curPID)) as integer
                end try
            end if
        end if
        if curIdx is 0 and curDB is not "" and curDB is not "0" then
            try
                set dbNumber to curDB as integer
                set curIdx to (index of (first track of pl whose database ID is dbNumber)) as integer
            end try
        end if
        if curIdx < 1 or curIdx > totalCount then
            set curIdx to 0
            try
                set curTitle to name of current track
                set curArtist to artist of current track
                set curIdx to (index of (first track of pl whose name is curTitle and artist is curArtist)) as integer
            end try
        end if
        \(window)
        \(column("name", "songNames"))
        \(column("artist", "songArtists"))
        \(column("album", "songAlbums"))
        \(column("duration", "songDurations"))
        \(column("id", "songIDs"))
        \(column("persistent ID", "songPIDs"))
        \(column("database ID", "songDBs"))
        set sep to character id 31
        set rowSep to character id 30
        set outLines to {plName & sep & totalCount & sep & curIdx & sep & plPID & sep & curPID & sep & curDB}
        repeat with j from 1 to (endIdx - startIdx + 1)
            set AppleScript's text item delimiters to sep
            set cells to {item j of songIDs, item j of songPIDs, item j of songNames, item j of songArtists, item j of songAlbums, item j of songDurations, (startIdx + j - 1), item j of songDBs}
            set end of outLines to cells as string
        end repeat
        set AppleScript's text item delimiters to rowSep
        return outLines as string
    end tell
    """

    static func play(_ entry: PlaylistEntry) -> String {
        let pid = identifier(entry.appleMusicPersistentID)
        let db = number(entry.appleMusicDatabaseID)
        let index = entry.appleMusicPlaylistIndex
        var commands: [String] = []
        if let index, index > 0 {
            // Keep repeated occurrences distinct. If the playlist changed after
            // rendering, never play the unrelated song now occupying that slot.
            if let playlistID = identifier(entry.appleMusicPlaylistID) {
                commands.append("if (persistent ID of current playlist as string) is not \(literal(playlistID)) then error \"播放列表已更改，请刷新。\"")
            }
            let check: String
            if let pid {
                check = "(persistent ID of candidateTrack as string) is \(literal(pid))"
            } else if let db {
                check = "(database ID of candidateTrack as string) is \(literal(db))"
            } else {
                check = "(name of candidateTrack is \(literal(entry.title)))"
                    + (entry.artist.isEmpty ? "" : " and (artist of candidateTrack is \(literal(entry.artist)))")
            }
            commands.append("""
            try
                set candidateTrack to track \(index) of current playlist
                if \(check) then
                    play candidateTrack
                    return
                end if
            end try
            """)
        }
        var predicates = [String]()
        if let pid { predicates.append("persistent ID is \(literal(pid))") }
        // Older history stored the object ID in the database ID field.
        if let db, index != nil || db != objectID(entry.id) { predicates.append("database ID is \(db)") }
        if index == nil, let id = objectID(entry.id) {
            predicates.append("id is \(id) and name is \(literal(entry.title))")
        }
        for container in index == nil ? ["current playlist", "library playlist 1"] : ["current playlist"] {
            for predicate in predicates {
                commands.append("""
                try
                    play (first track of \(container) whose \(predicate))
                    return
                end try
                """)
            }
        }
        commands.append("error \"无法定位这首歌，请刷新播放列表。\"")
        return commands.joined(separator: "\n")
    }
}
