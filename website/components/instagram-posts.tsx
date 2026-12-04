import Image from "next/image";
import { INSTAGRAM_POSTS, INSTAGRAM_URL, TIKTOK_URL } from "@/lib/story";

/**
 * The Instagram posts in lib/story.ts as cards: the post's first image (hosted
 * here) and its caption, opening the post on Instagram. Not Instagram's iframe
 * embed, which bounces logged-out visitors to a login page that can't be
 * framed. With no posts listed it's a plain invitation to follow along.
 */
export function InstagramPosts() {
  const posts = INSTAGRAM_POSTS;

  return (
    <div>
      {posts.length > 0 && (
        <div
          className={`grid gap-5 sm:grid-cols-2 ${
            posts.length >= 3 ? "lg:grid-cols-3" : "mx-auto max-w-4xl"
          }`}
        >
          {posts.map((post, i) => (
            <a
              key={post.url}
              href={post.url}
              target="_blank"
              rel="noopener noreferrer"
              data-track="story_instagram_post"
              data-reveal=""
              style={{ "--d": `${i * 80}ms` } as React.CSSProperties}
              className="lift group flex flex-col overflow-hidden rounded-3xl bg-white/[0.05]"
            >
              <Image
                src={post.image}
                alt={post.alt}
                width={864}
                height={1080}
                unoptimized
                className="block aspect-[4/5] w-full object-cover"
              />
              <div className="flex flex-1 flex-col gap-3 p-6">
                <p className="text-[15px] leading-relaxed text-white/75">
                  {post.caption}
                </p>
                <p className="mt-auto text-[14px] font-semibold text-white group-hover:underline">
                  See the post on Instagram
                </p>
              </div>
            </a>
          ))}
        </div>
      )}
      <div
        data-reveal=""
        className={`flex flex-col items-start gap-4 rounded-3xl bg-white/[0.05] p-7 sm:flex-row sm:items-center sm:justify-between ${posts.length ? "mt-8" : ""}`}
      >
        <div>
          <p className="font-heading text-[26px] leading-tight">
            Follow along.
          </p>
          <p className="mt-1 text-[15px] text-white/65">
            Day counts, Flamey&apos;s outfits, and what we&apos;re building
            next.
          </p>
        </div>
        <div className="flex flex-wrap gap-3">
          <a
            href={INSTAGRAM_URL}
            target="_blank"
            rel="noopener noreferrer"
            data-track="story_instagram"
            className="lift rounded-full bg-white px-5 py-3 text-[15px] font-semibold text-[#16090c] hover:bg-white/90"
          >
            @mileadayapp on Instagram
          </a>
          <a
            href={TIKTOK_URL}
            target="_blank"
            rel="noopener noreferrer"
            data-track="story_tiktok"
            className="lift rounded-full bg-white/[0.1] px-5 py-3 text-[15px] font-semibold text-white hover:bg-white/[0.16]"
          >
            TikTok
          </a>
        </div>
      </div>
    </div>
  );
}
