-- Radio stations that broadcast on the internet. The clients play them from their own address, not
-- through this server. It must be https: Apple devices don't open others.
CREATE TABLE radios (
    id          bigserial PRIMARY KEY,
    name        text NOT NULL,
    url         text NOT NULL UNIQUE,
    genre       text,
    position    integer NOT NULL DEFAULT 0,
    created_at  timestamptz NOT NULL DEFAULT now()
);

INSERT INTO radios (position, name, genre, url) VALUES
    (1, 'RockFM', 'Rock', 'https://rockfm-cope-rrcast.flumotion.com/cope/rockfm.mp3'),
    (2, 'LOS40', 'Hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40.mp3'),
    (3, 'LOS40 Classic', 'Classic hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_CLASSIC.mp3'),
    (4, 'Cadena 100', 'Hits', 'https://cadena100-streamers-mp3.flumotion.com/cope/cadena100.mp3'),
    (5, 'KISS FM', 'Classic hits', 'https://bbkissfm.kissfmradio.cires21.com/bbkissfm.mp3'),
    (6, 'Europa FM', 'Hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/EFMAAC.aac'),
    (7, 'Melodía FM', 'Classic hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/MELODIA_FMAAC.aac'),
    (8, 'Hit FM', 'Hits', 'https://hitfm.kissfmradio.cires21.com/hitfm.mp3'),
    (9, 'MegaStarFM', 'Hits', 'https://megastar-cope-rrcast.flumotion.com/cope/megastar.mp3'),
    (10, 'Cadena Dial', 'Spanish pop', 'https://playerservices.streamtheworld.com/api/livestream-redirect/CADENADIAL.mp3'),
    (11, 'Radiolé', 'Flamenco and copla', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOLE.mp3'),
    (12, 'Canal Fiesta', 'Spanish pop', 'https://rtva-live-radio.flumotion.com/rtva/cfr.mp3'),
    (13, 'LOS40 Urban', 'Urban', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_URBAN.mp3'),
    (14, 'LOS40 Dance', 'Dance', 'https://playerservices.streamtheworld.com/api/livestream-redirect/LOS40_DANCE.mp3'),
    (15, 'Flaix FM', 'Dance', 'https://stream.flaixfm.cat/icecast'),
    (16, 'Flaixbac', 'Hits', 'https://stream.flaixbac.cat/icecast'),
    (17, 'RAC105', 'Hits', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RAC105.mp3'),
    (18, 'Café del Mar', 'Chill out', 'https://streams.radio.co/se1a320b47/listen'),
    (19, 'Ibiza Sonica', 'Electronic', 'https://ibizasonica.streaming-pro.com:8000/ibizasonica'),
    (20, 'Radio 3', 'Alternative', 'https://dispatcher.rndfnk.com/crtve/rner3/main/mp3/high'),
    (21, 'Radio Clásica', 'Classical', 'https://dispatcher.rndfnk.com/crtve/rnerc/main/mp3/high'),
    (22, 'RNE', 'News and talk', 'https://dispatcher.rndfnk.com/crtve/rne1/mad/mp3/high'),
    (23, 'Radio 5', 'News and talk', 'https://dispatcher.rndfnk.com/crtve/rne5/mad/mp3/high'),
    (24, 'Cadena SER', 'News and talk', 'https://playerservices.streamtheworld.com/api/livestream-redirect/CADENASER.mp3'),
    (25, 'COPE', 'News and talk', 'https://net1-cope-rrcast.flumotion.com/cope/net1.mp3'),
    (26, 'Onda Cero', 'News and talk', 'https://playerservices.streamtheworld.com/api/livestream-redirect/OCAAC.aac'),
    (27, 'esRadio', 'News and talk', 'https://libertaddigital-radio-live1.flumotion.com/libertaddigital/ld-live1-med.aac'),
    (28, 'RAC1', 'News and talk', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RAC_1.mp3'),
    (29, 'Catalunya Ràdio', 'News and talk', 'https://shoutcast.ccma.cat/ccma/catalunyaradioHD.mp3'),
    (30, 'Radio Marca', 'Sports', 'https://playerservices.streamtheworld.com/api/livestream-redirect/RADIOMARCA_NACIONAL.mp3');
