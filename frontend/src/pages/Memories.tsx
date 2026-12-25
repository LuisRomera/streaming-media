import { Images } from "lucide-react";
import { SectionTabs } from "../components/nav";
import { PhotoGrid } from "../components/PhotoGrid";
import { Empty } from "../components/ui";
import { today } from "../lib/format";

export function Memories() {
  return (
    <>
      <SectionTabs section="/photos" />
      <PhotoGrid
        filter={{ memories: today() }}
        title="On this day"
        empty={
          <Empty icon={Images} title="Nothing on this day">
            Photos taken on today's date in earlier years appear here.
          </Empty>
        }
      />
    </>
  );
}
