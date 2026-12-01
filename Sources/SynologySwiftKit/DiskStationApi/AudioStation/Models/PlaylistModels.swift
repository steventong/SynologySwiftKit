//

//
//
//  Created by Steven on 2024/5/4.
//

import Foundation

public enum PlaylistRole: Sendable {
    case regular
    case sharedSongs
}

/// Intrinsic editing capabilities of the Audio Station playlist kind.
/// The server still enforces the current account's permissions when a mutation is requested.
public struct PlaylistCapabilities: Equatable, Sendable {
    public let canAddSongs: Bool
    public let canDelete: Bool
    public let canRename: Bool
}

// MARK: - Playlist

/// 播放列表数据模型
/// Playlist data model
public struct Playlist: Decodable, Sendable {
    private static let sharedSongsID = "playlist_personal_normal/__SYNO_AUDIO_SHARED_SONGS__"

    public var role: PlaylistRole {
        id == Self.sharedSongsID ? .sharedSongs : .regular
    }

    public var capabilities: PlaylistCapabilities {
        let editable = role != .sharedSongs
        return PlaylistCapabilities(canAddSongs: editable && type == "normal",
                                    canDelete: editable, canRename: editable)
    }

    /// 播放列表 ID / Playlist ID
    public var id: String
    /// 所属媒体库（"shared" 或 "personal"）/ Library ("shared" or "personal")
    public var library: String
    /// 播放列表名称 / Playlist name
    public var name: String
    /// 分享状态 / Sharing status
    public var sharingStatus: String
    /// 播放列表类型（"normal" 或 "smart"）/ Playlist type ("normal" or "smart")
    public var type: String
    /// 额外信息（包含歌曲列表等）/ Additional info (contains song list, etc.)
    public var additional: PlaylistAdditional?

    /// 播放列表中的歌曲（来自 additional）/ Songs in playlist (from additional)
    public var songs: [Song] {
        additional?.songs ?? []
    }
    /// 歌曲起始偏移量 / Song start offset
    public var songsOffset: Int {
        additional?.songsOffset ?? 0
    }
    /// 歌曲总数 / Total song count
    public var songsTotal: Int {
        additional?.songsTotal ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case id
        case library
        case name
        case sharingStatus = "sharing_status"
        case type
        case additional
    }
}

// MARK: - PlaylistAdditional

/// 播放列表额外信息
/// Playlist additional info
public struct PlaylistAdditional: Decodable, Sendable {
    /// 歌曲列表 / Song list
    public var songs: [Song]
    /// 歌曲起始偏移量 / Song start offset
    public var songsOffset: Int
    /// 歌曲总数 / Total song count
    public var songsTotal: Int

    enum CodingKeys: String, CodingKey {
        case songs
        case songsOffset = "songs_offset"
        case songsTotal = "songs_total"
    }
}

// MARK: - PlaylistReference

/// 播放列表引用（创建/重命名操作返回的轻量结果）
/// Playlist reference (lightweight result returned by create/rename operations)
public struct PlaylistReference: Sendable {
    public let id: String

    public init(id: String) {
        self.id = id
    }
}

// MARK: - PlaylistDeletionResult

/// 播放列表删除结果
/// Playlist deletion result
public struct PlaylistDeletionResult: Sendable {
    /// 请求删除的播放列表 ID / Requested playlist ID
    public let requestedID: String
    /// 删除失败的子条目 ID 列表 / Failed item IDs
    public let failedItemIDs: [String]

    public init(requestedID: String, failedItemIDs: [String]) {
        self.requestedID = requestedID
        self.failedItemIDs = failedItemIDs
    }

    /// 是否完全删除成功 / Whether deletion was fully successful
    public var deleted: Bool {
        failedItemIDs.isEmpty
    }
}

// MARK: - PlaylistMutationResult

/// 播放列表修改操作结果（添加歌曲/移除歌曲等）
/// Playlist mutation result (add songs, remove songs, etc.)
public struct PlaylistMutationResult: Sendable {
    /// 被操作的播放列表 ID / Playlist ID that was modified
    public let playlistID: String

    public init(playlistID: String) {
        self.playlistID = playlistID
    }
}

// MARK: - SmartPlaylistMatchRule

/// 智能播放列表规则匹配方式
/// Smart playlist rule match mode
public enum SmartPlaylistMatchRule: String, Sendable {
    /// 所有规则均需满足（AND）/ All rules must match (AND)
    case all = "and"
    /// 任意规则满足即可（OR）/ Any rule matches (OR)
    case any = "or"
}

// MARK: - SmartPlaylistRule

/// 智能播放列表规则：字符串规则按字段比较文字，日期规则按「添加日期」做相对时间筛选。值按原样编码，不做校验或规范化。
/// Smart playlist rule: string rules compare text fields; the date rule filters by relative "date added".
/// Values are encoded unchanged, without validation or normalization.
///
/// 服务端对智能播放列表的歌曲固定按专辑、碟号、曲号、路径排序，规则只决定哪些歌入选，不决定顺序。
/// The server always orders smart playlist songs by album, disc, track and path; rules select songs but never order them.
public struct SmartPlaylistRule: Encodable, Sendable {
    /// 字符串规则字段 / String rule field
    public enum Field: Int, Sendable {
        case artist = 1
        case album = 2
        case genre = 3
        case path = 4
        case albumArtist = 11
        case composer = 12
    }

    /// 字符串比较方式 / String comparison
    public enum Comparison: Int, Sendable {
        case equals = 1
        case notEquals = 2
        case contains = 4
        case notContains = 8
    }

    /// 添加日期的相对比较 / Relative comparison for date added
    public enum DateAddedComparison: Int, Sendable {
        /// 在最近 N 个时间单位内添加 / Added within the last N units
        case inLast = 1024
        /// 不在最近 N 个时间单位内添加 / Not added within the last N units
        case notInLast = 2048
    }

    /// 相对时间单位 / Relative time unit
    public enum DateInterval: Int, Sendable {
        case days = 1
        case weeks = 2
        case months = 4
    }

    /// 「添加日期」在服务端的字段编号 / Server tag number for "date added"
    private static let dateAddedTag = 10

    private let tag: Int
    private let op: Int
    private let tagValue: String
    /// 字符串规则没有时间单位，编码为 0 / String rules have no time unit and encode 0
    private let interval: Int

    public init(field: Field, comparison: Comparison, value: String) {
        tag = field.rawValue
        op = comparison.rawValue
        tagValue = value
        interval = 0
    }

    /// 按添加日期筛选，例如 `.inLast`、30、`.days` 表示最近 30 天添加的歌曲。
    /// Filters by date added, e.g. `.inLast`, 30, `.days` selects songs added in the last 30 days.
    public init(dateAdded comparison: DateAddedComparison, amount: Int, unit: DateInterval) {
        tag = Self.dateAddedTag
        op = comparison.rawValue
        tagValue = String(amount)
        interval = unit.rawValue
    }

    private enum CodingKeys: String, CodingKey {
        case tag
        case op
        case tagValue = "tagval"
        case interval
    }
}

// MARK: - SmartPlaylistDefinition

/// 智能播放列表定义（创建时传入）
/// Smart playlist definition (passed when creating)
public struct SmartPlaylistDefinition: Sendable {
    /// 媒体库范围 / Library scope
    public let scope: SynologyLibraryScope
    /// 规则匹配方式（AND/OR）/ Rule match mode (AND/OR)
    public let matchRule: SmartPlaylistMatchRule
    /// 规则 / Rules
    public let rules: [SmartPlaylistRule]

    public init(scope: SynologyLibraryScope, matchRule: SmartPlaylistMatchRule, rules: [SmartPlaylistRule]) {
        self.scope = scope
        self.matchRule = matchRule
        self.rules = rules
    }
}

struct PlaylistListResult: Decodable, Sendable {
    public let offset: Int
    public let total: Int
    public let playlists: [Playlist]

    enum CodingKeys: String, CodingKey {
        case offset
        case total
        case playlists
    }
}


struct PlaylistGetInfoResult: Decodable, Sendable {
    public var playlists: [Playlist]
}

struct PlaylistCreateResult: Decodable, Sendable {
    public var id: String
}

struct PlaylistRenameResult: Decodable, Sendable {
    public var id: String
}

struct PlaylistDeleteResult: Decodable, Sendable {
    public var errors: [String]
}
