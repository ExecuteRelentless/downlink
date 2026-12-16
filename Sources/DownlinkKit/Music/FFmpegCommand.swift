import Foundation

/// Builds `ffmpeg` CLI arguments for remuxing/transcoding and writing tags + cover art.
public enum FFmpegCommand {
    private static let aacCompatibleExtensions: Set<String> = ["m4a", "mp4", "aac", "m4b"]
    private static let passthroughCoverExtensions: Set<String> = ["jpg", "jpeg", "png"]

    public static func arguments(
        inputAudio: URL,
        coverArt: URL?,
        output: URL,
        track: SpotifyTrack,
        format: MusicFormat
    ) -> [String] {
        var args = ["-y", "-hide_banner", "-loglevel", "error", "-i", inputAudio.path]
        if let coverArt {
            args += ["-i", coverArt.path]
        }

        args += ["-map", "0:a:0"]
        if coverArt != nil {
            args += ["-map", "1:v:0"]
        }

        switch format {
        case .m4a:
            if aacCompatibleExtensions.contains(inputAudio.pathExtension.lowercased()) {
                args += ["-c:a", "copy"]
            } else {
                args += ["-c:a", "aac", "-b:a", "256k"]
            }
            args += ["-f", "ipod", "-movflags", "+faststart"]
        case .mp3:
            args += ["-c:a", "libmp3lame", "-q:a", "0", "-id3v2_version", "3"]
        }

        if let coverArt {
            let coverExt = coverArt.pathExtension.lowercased()
            let codec = passthroughCoverExtensions.contains(coverExt) ? "copy" : "mjpeg"
            args += ["-c:v", codec, "-disposition:v:0", "attached_pic"]
        }

        args += ["-metadata", "title=\(track.title)"]
        args += ["-metadata", "artist=\(track.artistDisplay)"]
        args += ["-metadata", "album_artist=\(track.primaryArtist)"]
        if let album = track.album, !album.isEmpty {
            args += ["-metadata", "album=\(album)"]
        }
        if let trackNumber = track.trackNumber, trackNumber > 0 {
            args += ["-metadata", "track=\(trackNumber)"]
        }
        if let discNumber = track.discNumber, discNumber > 0 {
            args += ["-metadata", "disc=\(discNumber)"]
        }
        if let year = track.year {
            args += ["-metadata", "date=\(year)"]
        }

        args.append(output.path)
        return args
    }
}
