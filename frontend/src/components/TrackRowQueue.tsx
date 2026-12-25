import { ChevronDown, ChevronUp, GripVertical, Music2, X } from "lucide-react";
import { useState } from "react";
import { artwork } from "../lib/api";
import { music } from "../lib/music";
import type { Track } from "../lib/types";
import { VirtualList } from "./scroll";
import { cx, IconButton, Picture } from "./ui";

/** Queue rows: reorder by dragging, or with the arrow buttons on touch screens. */
export function TrackRowQueue({ queue, index }: { queue: Track[]; index: number }) {
  const [drag, setDrag] = useState<{ from: number; over: number } | null>(null);
  return (
    <VirtualList
      items={queue}
      rowHeight={56}
      itemKey={(t, i) => `${t.id}-${i}`}
      render={(t, i) => (
        <div
          draggable
          onDragStart={() => setDrag({ from: i, over: i })}
          onDragOver={(e) => {
            e.preventDefault();
            if (drag && drag.over !== i) setDrag({ ...drag, over: i });
          }}
          onDrop={() => drag && music.move(drag.from, i)}
          onDragEnd={() => setDrag(null)}
          className={cx(
            "group flex h-13 items-center gap-2 rounded-lg px-2 hover:bg-ink/10",
            i === index && "bg-ink/12",
            drag?.over === i && "ring-1 ring-accent",
          )}
        >
          <GripVertical className="hidden size-4 shrink-0 cursor-grab text-faint md:block" />
          <button type="button" onClick={() => music.jump(i)} className="flex min-w-0 flex-1 items-center gap-3 text-left">
            <Picture src={t.cover && artwork(t.cover)} icon={Music2} className="size-9 shrink-0 rounded-md" />
            <span className="min-w-0">
              <span className={cx("block truncate text-sm", i === index && "text-accent")}>{t.title}</span>
              <span className="block truncate text-xs text-faint">{t.artist}</span>
            </span>
          </button>
          <span className="flex md:hidden">
            <IconButton icon={ChevronUp} size={16} label={`Move ${t.title} up`} disabled={i === 0} onClick={() => music.move(i, i - 1)} />
            <IconButton icon={ChevronDown} size={16} label={`Move ${t.title} down`} disabled={i === queue.length - 1} onClick={() => music.move(i, i + 1)} />
          </span>
          <IconButton icon={X} size={16} label={`Remove ${t.title}`} onClick={() => music.remove(i)} />
        </div>
      )}
    />
  );
}
