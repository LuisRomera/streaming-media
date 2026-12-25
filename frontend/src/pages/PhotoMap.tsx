import { keepPreviousData, useQuery } from "@tanstack/react-query";
import L from "leaflet";
import "leaflet/dist/leaflet.css";
import { ArrowLeft, MapPin } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { Link, useNavigate, useSearchParams } from "react-router";
import { SectionTabs } from "../components/nav";
import { PhotoGrid } from "../components/PhotoGrid";
import { Empty, Failure, Spinner } from "../components/ui";
import { api, thumb } from "../lib/api";
import { count } from "../lib/format";
import { bounds, viewArea } from "../lib/map";
import type { PhotoMap as MapData } from "../lib/types";

const WORLD = "-90,-180,90,180";
/** Where the map was left, to come back to it from the photos of a place. */
let last: { center: L.LatLng; zoom: number } | undefined;

export function PhotoMap() {
  const [params] = useSearchParams();
  const area = params.get("area");
  return (
    <>
      <SectionTabs section="/photos" />
      {area ? (
        <>
          <Link to="/photos/map" className="mb-1 flex w-fit items-center gap-1.5 text-sm text-faint hover:text-ink">
            <ArrowLeft size={14} /> Map
          </Link>
          <PhotoGrid key={area} filter={{ area }} title="Photos here" empty={<Empty icon={MapPin} title="There are no photos here now" />} />
        </>
      ) : (
        <Overview />
      )}
    </>
  );
}

/** Opens showing every place, so that has to be known first. */
function Overview() {
  const { data, error, refetch } = useQuery({
    queryKey: ["photos", "map", WORLD, 1],
    queryFn: () => api.get<MapData>("/photos/map", { area: WORLD, zoom: 1 }),
  });
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  if (!data.area)
    return (
      <Empty icon={MapPin} title="No photos with a location">
        Phones save where a photo was taken when their camera is allowed to know the location.
      </Empty>
    );
  return <Places all={data.area} total={data.total} />;
}

function Places({ all, total }: { all: string; total: number }) {
  const box = useRef<HTMLDivElement>(null);
  const [map, setMap] = useState<L.Map | null>(null);
  const [view, setView] = useState<{ area: string; zoom: number } | null>(null);
  const navigate = useNavigate();
  const start = useRef(all);

  useEffect(() => {
    if (!box.current) return;
    const m = L.map(box.current, { minZoom: 2, maxZoom: 19, worldCopyJump: true });
    L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
      maxZoom: 19,
      attribution: '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noreferrer">OpenStreetMap</a>',
      // Its servers refuse requests that don't say which site they come from.
      referrerPolicy: "strict-origin-when-cross-origin",
    }).addTo(m);
    const moved = () => {
      last = { center: m.getCenter(), zoom: m.getZoom() };
      setView({ area: viewArea(m.getBounds()), zoom: m.getZoom() });
    };
    m.on("moveend", moved);
    if (last) m.setView(last.center, last.zoom);
    else m.fitBounds(bounds(start.current), { padding: [50, 50], maxZoom: 13 });
    setMap(m);
    const resized = new ResizeObserver(() => m.invalidateSize());
    resized.observe(box.current);
    return () => {
      resized.disconnect();
      m.remove();
      setMap(null);
    };
  }, []);

  const { data, error } = useQuery({
    queryKey: ["photos", "map", view?.area, view?.zoom],
    queryFn: ({ signal }) => api.get<MapData>("/photos/map", { ...view }, signal),
    enabled: !!view,
    placeholderData: keepPreviousData,
  });

  useEffect(() => {
    if (!map || !data) return;
    const layer = L.layerGroup(
      data.groups.map((g) =>
        L.marker([g.latitude, g.longitude], {
          title: count(g.count, "photo"),
          icon: L.divIcon({
            className: "photo-pin",
            iconSize: [52, 52],
            html: `<img src="${thumb(g.cover, "sm", g.rotation)}" alt="">${g.count > 1 ? `<span>${g.count.toLocaleString()}</span>` : ""}`,
          }),
        }).on("click", () => void navigate(`/photos/map?area=${g.area}`)),
      ),
    ).addTo(map);
    return () => {
      layer.remove();
    };
  }, [map, data, navigate]);

  return (
    <>
      <h1 className="display mb-4 text-2xl md:text-[28px]">
        Map
        <span className="ml-2.5 text-base font-normal text-faint">{total.toLocaleString()}</span>
      </h1>
      {error && (
        <p role="alert" className="mb-3 text-sm text-danger">
          The photos of this area couldn't be loaded.
        </p>
      )}
      <div ref={box} className="isolate h-[calc(100dvh-15rem)] min-h-80 overflow-hidden rounded-2xl bg-panel lg:h-[calc(100dvh-9rem)]" />
    </>
  );
}
