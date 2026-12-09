import { RefObject, useEffect, useRef } from "react";
import gsap from "gsap";
import { ScrollTrigger } from "gsap/ScrollTrigger";
import { Song } from "../types";
import { IconMusic } from "../Icons";

gsap.registerPlugin(ScrollTrigger);

interface AcousticStageProps {
  currentSong: Song | null;
  isPlaying: boolean;
  isPreparing: boolean;
  isOnline: boolean;
  mainRef: RefObject<HTMLElement | null>;
}

const WAVE_PEAKS = [0.42, 0.72, 0.55, 0.94, 0.68, 1.0, 0.82, 0.6, 0.9, 0.5, 0.76, 0.45];

export function AcousticStage({
  currentSong,
  isPlaying,
  isPreparing,
  isOnline,
  mainRef,
}: AcousticStageProps) {
  const stageRef = useRef<HTMLElement | null>(null);
  const waveTlRef = useRef<gsap.core.Timeline | null>(null);
  const reduceMotionRef = useRef(false);

  useEffect(() => {
    const stageEl = stageRef.current;
    const scrollerEl = mainRef.current;
    if (!stageEl || !scrollerEl) return;

    const mm = gsap.matchMedia();

    mm.add(
      {
        reduceMotion: "(prefers-reduced-motion: reduce)",
      },
      (context) => {
        const reduceMotion = Boolean(context.conditions?.reduceMotion);
        reduceMotionRef.current = reduceMotion;

        if (reduceMotion) {
          gsap.set(".wave-bar", { scaleY: 0.28, transformOrigin: "50% 100%" });
          return;
        }

        gsap.to(".stage-parallax", {
          y: -12,
          opacity: 0.55,
          ease: "none",
          scrollTrigger: {
            trigger: stageEl,
            scroller: scrollerEl,
            start: "top top",
            end: "bottom top",
            scrub: 0.4,
          },
        });

        gsap.set(".wave-bar", { scaleY: 0.22, transformOrigin: "50% 100%" });

        const tl = gsap.timeline({ paused: true, repeat: -1, yoyo: true });
        tl.to(".wave-bar", {
          scaleY: (idx: number) => WAVE_PEAKS[idx % WAVE_PEAKS.length],
          duration: 0.42,
          ease: "sine.inOut",
          stagger: { each: 0.045, from: "center" },
        });
        waveTlRef.current = tl;

        return () => {
          tl.kill();
          waveTlRef.current = null;
        };
      },
      stageRef
    );

    return () => {
      mm.revert();
    };
  }, [mainRef]);

  useEffect(() => {
    const tl = waveTlRef.current;
    if (reduceMotionRef.current) return;

    if (isPlaying && tl) {
      tl.play();
    } else {
      tl?.pause();
      if (stageRef.current) {
        gsap.to(stageRef.current.querySelectorAll(".wave-bar"), {
          scaleY: 0.22,
          duration: 0.22,
          ease: "power2.out",
          overwrite: "auto",
        });
      }
    }
  }, [isPlaying]);

  const statusText = isPreparing
    ? "Đang tải cache..."
    : currentSong
      ? `${currentSong.artist}${currentSong.source_note ? ` • ${currentSong.source_note}` : ""}`
      : isOnline
        ? "Sẵn sàng phát đa nguồn • Offline cache 30 ngày"
        : "Chế độ ngoại tuyến • Phát từ thư viện và cache máy";

  return (
    <section ref={stageRef} className="acoustic-stage" aria-label="Trạng thái phát nhạc">
      <div className="stage-parallax">
        <div className="stage-identity choreo-lead">
          {currentSong?.thumbnail_url ? (
            <img
              className="stage-cover"
              src={currentSong.thumbnail_url}
              alt=""
              loading="eager"
              decoding="async"
            />
          ) : (
            <div className="stage-cover stage-cover-empty">
              <IconMusic size={20} />
            </div>
          )}
          <div className="stage-copy">
            <h2 className="stage-title">
              {currentSong ? currentSong.title : "Easily Listen"}
            </h2>
            <p className="stage-sub">{statusText}</p>
          </div>
        </div>

        <div className="stage-telemetry choreo-support">
          <div className="stage-meta">
            <span className={`status-dot ${isPlaying ? "live" : ""}`} />
            <span className="mono-label">
              {isPreparing ? "BUFFER" : isPlaying ? "PLAYING" : currentSong ? "PAUSED" : "STANDBY"}
            </span>
          </div>
          <svg
            className="stage-wave"
            width="84"
            height="28"
            viewBox="0 0 84 28"
            fill="none"
            aria-hidden="true"
          >
            {WAVE_PEAKS.map((_, idx) => (
              <rect
                key={idx}
                className="wave-bar"
                x={idx * 7}
                y={2}
                width={3}
                height={24}
                rx={1.5}
                fill={isPlaying ? "var(--accent)" : "var(--text-muted)"}
              />
            ))}
          </svg>
        </div>
      </div>
    </section>
  );
}
