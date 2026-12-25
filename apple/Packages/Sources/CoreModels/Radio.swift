import Foundation

/// A station that broadcasts on the internet. It is played from its own address, not through the server.
public struct Radio: Codable, Sendable, Hashable, Identifiable {
    public var id: MediaID
    public var name: String
    public var url: String
    public var genre: String?
    /// Picture in the server. Older servers don't have them.
    public var image: String?
    public init(id: MediaID, name: String, url: String, genre: String? = nil, image: String? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.genre = genre
        self.image = image
    }

    /// Start of the name of the sign that is drawn for a station without a picture.
    public static let sign = "station:"
    /// Used as a song so that it shares the player. The identifier can't be the one of a file.
    public var track: Track {
        Track(id: -id, title: name, artist: genre ?? "Radio", album: "Radio", cover: image ?? Self.sign + name, durationMs: 0, ext: nil, stream: url)
    }

    /// Colour of a station in degrees, always the same for its name. The web uses the same one.
    public static func hue(_ name: String) -> Int { name.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 100_003 } % 360 }
    /// What people type, as an address: `radio.com/live` is https.
    public static func address(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.contains(/^[A-Za-z][A-Za-z0-9+.\-]*:/) ? t : "https://" + t
    }

    /// The ones that the server starts with, for older servers and for when it can't be reached.
    public static let builtIn: [Radio] = [
        .init(id: 1, name: "RockFM", url: "https://rockfm-cope-rrcast.flumotion.com/cope/rockfm.mp3", genre: "Rock"),
        .init(id: 2, name: "LOS40", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40.mp3", genre: "Hits"),
        .init(id: 3, name: "LOS40 Classic", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_CLASSIC.mp3", genre: "Classic hits"),
        .init(id: 4, name: "Cadena 100", url: "https://cadena100-streamers-mp3.flumotion.com/cope/cadena100.mp3", genre: "Hits"),
        .init(id: 5, name: "KISS FM", url: "https://bbkissfm.kissfmradio.cires21.com/bbkissfm.mp3", genre: "Classic hits"),
        .init(id: 6, name: "Europa FM", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/EFMAAC.aac", genre: "Hits"),
        .init(id: 7, name: "Melodía FM", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/MELODIA_FMAAC.aac", genre: "Classic hits"),
        .init(id: 8, name: "Hit FM", url: "https://hitfm.kissfmradio.cires21.com/hitfm.mp3", genre: "Hits"),
        .init(id: 9, name: "MegaStarFM", url: "https://megastar-cope-rrcast.flumotion.com/cope/megastar.mp3", genre: "Hits"),
        .init(id: 10, name: "Cadena Dial", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/CADENADIAL.mp3", genre: "Spanish pop"),
        .init(id: 11, name: "Radiolé", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOLE.mp3", genre: "Flamenco and copla"),
        .init(id: 12, name: "Canal Fiesta", url: "https://rtva-live-radio.flumotion.com/rtva/cfr.mp3", genre: "Spanish pop"),
        .init(id: 13, name: "LOS40 Urban", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_URBAN.mp3", genre: "Urban"),
        .init(id: 14, name: "LOS40 Dance", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_DANCE.mp3", genre: "Dance"),
        .init(id: 15, name: "Flaix FM", url: "https://stream.flaixfm.cat/icecast", genre: "Dance"),
        .init(id: 16, name: "Flaixbac", url: "https://stream.flaixbac.cat/icecast", genre: "Hits"),
        .init(id: 17, name: "RAC105", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/RAC105.mp3", genre: "Hits"),
        .init(id: 18, name: "Café del Mar", url: "https://streams.radio.co/se1a320b47/listen", genre: "Chill out"),
        .init(id: 19, name: "Ibiza Sonica", url: "https://ibizasonica.streaming-pro.com:8000/ibizasonica", genre: "Electronic"),
        .init(id: 20, name: "Radio 3", url: "https://dispatcher.rndfnk.com/crtve/rner3/main/mp3/high", genre: "Alternative"),
        .init(id: 21, name: "Radio Clásica", url: "https://dispatcher.rndfnk.com/crtve/rnerc/main/mp3/high", genre: "Classical"),
        .init(id: 22, name: "RNE", url: "https://dispatcher.rndfnk.com/crtve/rne1/mad/mp3/high", genre: "News and talk"),
        .init(id: 23, name: "Radio 5", url: "https://dispatcher.rndfnk.com/crtve/rne5/mad/mp3/high", genre: "News and talk"),
        .init(id: 24, name: "Cadena SER", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/CADENASER.mp3", genre: "News and talk"),
        .init(id: 25, name: "COPE", url: "https://net1-cope-rrcast.flumotion.com/cope/net1.mp3", genre: "News and talk"),
        .init(id: 26, name: "Onda Cero", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/OCAAC.aac", genre: "News and talk"),
        .init(id: 27, name: "esRadio", url: "https://libertaddigital-radio-live1.flumotion.com/libertaddigital/ld-live1-med.aac", genre: "News and talk"),
        .init(id: 28, name: "RAC1", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/RAC_1.mp3", genre: "News and talk"),
        .init(id: 29, name: "Catalunya Ràdio", url: "https://shoutcast.ccma.cat/ccma/catalunyaradioHD.mp3", genre: "News and talk"),
        .init(id: 30, name: "Radio Marca", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOMARCA_NACIONAL.mp3", genre: "Sports"),
    ]
}
