import { useRef } from "react";

// The click wheel: drag around the ring to scroll, tap its edges for Menu / ⏮ / ⏭ / ⏯,
// press the centre to select. One tick every 24° of travel.

const TICK = (24 * Math.PI) / 180;

export type WheelHandlers = {
  onScroll: (delta: number) => void;
  onMenu: () => void;
  onPrev: () => void;
  onNext: () => void;
  onPlayPause: () => void;
  onSelect: () => void;
};

export function ClickWheel(h: WheelHandlers) {
  const ring = useRef<HTMLDivElement>(null);
  const drag = useRef<{ angle: number; acc: number; moved: number; x: number; y: number } | null>(null);

  const angleAt = (x: number, y: number) => {
    const r = ring.current!.getBoundingClientRect();
    return Math.atan2(y - (r.top + r.height / 2), x - (r.left + r.width / 2));
  };

  const down = (e: React.PointerEvent) => {
    if ((e.target as HTMLElement).closest(".mw-center")) return;
    ring.current!.setPointerCapture(e.pointerId);
    drag.current = { angle: angleAt(e.clientX, e.clientY), acc: 0, moved: 0, x: e.clientX, y: e.clientY };
  };
  const move = (e: React.PointerEvent) => {
    const d = drag.current;
    if (!d) return;
    const a = angleAt(e.clientX, e.clientY);
    let delta = a - d.angle;
    if (delta > Math.PI) delta -= 2 * Math.PI;
    if (delta < -Math.PI) delta += 2 * Math.PI;
    d.angle = a;
    d.acc += delta;
    d.moved += Math.abs(delta);
    while (Math.abs(d.acc) >= TICK) {
      const step = Math.sign(d.acc);
      h.onScroll(step);
      d.acc -= step * TICK;
    }
  };
  const up = (e: React.PointerEvent) => {
    const d = drag.current;
    drag.current = null;
    if (!d || d.moved > 0.35) return;
    // A tap: which edge?
    const r = ring.current!.getBoundingClientRect();
    const dx = e.clientX - (r.left + r.width / 2), dy = e.clientY - (r.top + r.height / 2);
    if (Math.abs(dy) > Math.abs(dx)) (dy < 0 ? h.onMenu : h.onPlayPause)();
    else (dx < 0 ? h.onPrev : h.onNext)();
  };

  return (
    <div
      ref={ring}
      className="mw-wheel"
      onPointerDown={down}
      onPointerMove={move}
      onPointerUp={up}
      onPointerCancel={() => (drag.current = null)}
      onContextMenu={(e) => e.preventDefault()}
    >
      <span className="mw-label mw-top">MENU</span>
      <svg className="mw-label mw-left" width="34" height="28" viewBox="0 0 34 28" aria-hidden="true">
        <rect x="1" y="4" width="4" height="20" />
        <path d="M19 4 6 14l13 10zM33 4 20 14l13 10z" />
      </svg>
      <svg className="mw-label mw-right" width="34" height="28" viewBox="0 0 34 28" aria-hidden="true">
        <path d="M1 4l13 10L1 24zM15 4l13 10-13 10z" />
        <rect x="29" y="4" width="4" height="20" />
      </svg>
      <svg className="mw-label mw-bottom" width="36" height="24" viewBox="0 0 36 24" aria-hidden="true">
        <path d="M1 2l16 10L1 22z" />
        <rect x="21" y="2" width="5" height="20" />
        <rect x="30" y="2" width="5" height="20" />
      </svg>
      <button className="mw-center" aria-label="Select" onClick={h.onSelect} />
    </div>
  );
}
