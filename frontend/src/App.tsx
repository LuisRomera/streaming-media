import { QueryClientProvider, useQuery } from "@tanstack/react-query";
import { SearchX } from "lucide-react";
import { Component, lazy, Suspense, type ComponentType, type ReactNode } from "react";
import { createBrowserRouter, Outlet, RouterProvider } from "react-router";
import { Layout } from "./components/Layout";
import { Slideshow } from "./components/Slideshow";
import { Button, Empty, Failure, Overlays, Spinner } from "./components/ui";
import { api, queryClient } from "./lib/api";
import { useServerEvents } from "./lib/events";
import { Home } from "./pages/Home";
import { Login } from "./pages/Login";

/** Lazy named export, so each section is its own bundle. */
function page<M extends Record<string, unknown>>(load: () => Promise<M>, name: keyof M) {
  return lazy(async () => ({ default: (await load())[name] as ComponentType<object> }));
}
const photos = () => import("./pages/Photos");
const musicPages = () => import("./pages/Music");
const Titles = lazy(async () => ({ default: (await import("./pages/Titles")).Titles }));
const TitleDetail = page(() => import("./pages/TitleDetail"), "TitleDetail");
const Watch = page(() => import("./pages/Watch"), "Watch");
const Files = page(() => import("./pages/Files"), "Files");
const Libraries = page(() => import("./pages/Libraries"), "Libraries");
const Settings = page(() => import("./pages/Settings"), "Settings");
const Search = page(() => import("./pages/Search"), "Search");
const Memories = page(() => import("./pages/Memories"), "Memories");
const PhotoMap = page(() => import("./pages/PhotoMap"), "PhotoMap");
const Duplicates = page(() => import("./pages/Duplicates"), "Duplicates");
const Watchlist = page(() => import("./pages/Watchlist"), "Watchlist");
const Shared = page(() => import("./pages/Shared"), "Shared");
const Timeline = page(photos, "Timeline");
const Favorites = page(photos, "Favorites");
const UndatedPhotos = page(photos, "Undated");
const PhotoAlbums = page(photos, "Albums");
const PhotoAlbumPage = page(photos, "PhotoAlbumPage");
const PhotoFolders = page(photos, "Folders");
const MusicLayout = page(musicPages, "MusicLayout");
const Albums = page(musicPages, "Albums");
const Artists = page(musicPages, "Artists");
const Tracks = page(musicPages, "Tracks");
const Genres = page(musicPages, "Genres");
const MusicFolders = page(musicPages, "MusicFolders");
const Playlists = page(musicPages, "Playlists");
const PlaylistPage = page(musicPages, "PlaylistPage");
const AlbumPage = page(musicPages, "AlbumPage");
const ArtistPage = page(musicPages, "ArtistPage");

interface Me {
  authenticated: boolean;
  auth_enabled: boolean;
}

const useMe = () => useQuery({ queryKey: ["me"], queryFn: () => api.get<Me>("/auth/me"), staleTime: Infinity });

function Gate() {
  const { data, error, refetch } = useMe();
  useServerEvents(!!data?.authenticated);
  if (error && !data) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner className="h-full items-center" />;
  if (!data.authenticated) return <Login />;
  return (
    <>
      <Outlet />
      <Slideshow />
    </>
  );
}

function Shell() {
  const { data } = useMe();
  return <Layout authEnabled={!!data?.auth_enabled} />;
}

const router = createBrowserRouter([
  // Outside of the gate: whoever opens it has no password.
  {
    path: "/s/:token",
    element: (
      <Suspense fallback={<Spinner />}>
        <Shared />
      </Suspense>
    ),
    errorElement: <Broken />,
  },
  {
    element: <Gate />,
    errorElement: <Broken />,
    children: [
      { path: "/watch/:id", element: <Watch /> },
      {
        element: <Shell />,
        children: [
          { path: "/", element: <Home /> },
          { path: "/search", element: <Search /> },
          { path: "/movies", element: <Titles key="movies" category="movies" /> },
          { path: "/shows", element: <Titles key="shows" category="shows" /> },
          { path: "/documentaries", element: <Titles key="documentaries" category="documentaries" /> },
          { path: "/watchlist", element: <Watchlist /> },
          { path: "/title/:id", element: <TitleDetail /> },
          { path: "/photos", element: <Timeline /> },
          { path: "/photos/favorites", element: <Favorites /> },
          { path: "/photos/undated", element: <UndatedPhotos /> },
          { path: "/photos/albums", element: <PhotoAlbums /> },
          { path: "/photos/albums/:id", element: <PhotoAlbumPage /> },
          { path: "/photos/memories", element: <Memories /> },
          { path: "/photos/map", element: <PhotoMap /> },
          { path: "/photos/duplicates", element: <Duplicates /> },
          { path: "/photos/folders", element: <PhotoFolders /> },
          {
            path: "/music",
            element: <MusicLayout />,
            children: [
              { index: true, element: <Albums /> },
              { path: "artists", element: <Artists /> },
              { path: "tracks", element: <Tracks /> },
              { path: "genres", element: <Genres /> },
              { path: "folders", element: <MusicFolders /> },
              { path: "playlists", element: <Playlists /> },
              { path: "playlist/:id", element: <PlaylistPage /> },
              { path: "album/:id", element: <AlbumPage /> },
              { path: "artist/:id", element: <ArtistPage /> },
            ],
          },
          { path: "/files", element: <Files /> },
          { path: "/libraries", element: <Libraries /> },
          { path: "/settings", element: <Settings /> },
          { path: "*", element: <Empty icon={SearchX} title="This page doesn't exist" /> },
        ],
      },
    ],
  },
]);

/** Also reached when a page's bundle is gone after the server was updated. */
function Broken() {
  return (
    <div className="flex h-full flex-col items-center justify-center gap-4 text-center">
      <p>This page couldn't be displayed.</p>
      <Button variant="primary" onClick={() => window.location.reload()}>
        Reload
      </Button>
    </div>
  );
}

class Boundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  state = { failed: false };
  static getDerivedStateFromError() {
    return { failed: true };
  }
  render() {
    return this.state.failed ? <Broken /> : this.props.children;
  }
}

export function App() {
  return (
    <Boundary>
      <QueryClientProvider client={queryClient}>
        <RouterProvider router={router} />
        <Overlays />
      </QueryClientProvider>
    </Boundary>
  );
}
