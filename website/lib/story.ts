// Our story, as data: the day the bet started, and the Instagram posts the
// story page shows. Add a post by saving its first image as
// public/images/instagram/<post id>.webp (WebP q82, ~864px wide) and adding
// its link + caption below; the page shows them in this order.

/** The day of the bet (May 13, 2025): day 1 of the founders' streak. */
export const STORY_START = new Date(2025, 4, 13);

/** Whole days since the bet started (the founders' streak). */
export function founderStreakDays(now = new Date()): number {
  return Math.floor((now.getTime() - STORY_START.getTime()) / 86_400_000);
}

/** The month a streak reached `day` (e.g. "August 2025"). */
export function monthOfDay(day: number): string {
  const d = new Date(STORY_START.getTime() + (day - 1) * 86_400_000);
  return d.toLocaleDateString("en-US", { month: "long", year: "numeric" });
}

/**
 * Instagram posts to show on /story, newest or best first. Drawn as our own
 * cards (the post's first image, hosted here, + caption) linking out, never
 * Instagram's iframe embed: logged-out visitors often get bounced to its login
 * page, which refuses to be framed, and the section showed two broken frames.
 */
export interface InstagramPost {
  url: string;
  /** Under public/, e.g. /images/instagram/<post id>.webp */
  image: string;
  alt: string;
  caption: string;
}

export const INSTAGRAM_POSTS: InstagramPost[] = [
  {
    url: "https://www.instagram.com/p/Dej6dY-AeX1/",
    image: "/images/instagram/Dej6dY-AeX1.webp",
    alt: "Who made Mile A Day? Rob and Dave as kids, in Halloween costumes.",
    caption:
      "Two best friends since freshman year, and one very stupid bet: get your mile in every single day, walk or run, and whoever misses first buys the other a Call of Duty skin.",
  },
  {
    url: "https://www.instagram.com/p/DfVsTIvN_OR/",
    image: "/images/instagram/DfVsTIvN_OR.webp",
    alt: "Two humans and a flame: Rob and Dave crouched beside Flamey, who says he's the boss.",
    caption:
      "We're not a very big team here at Mile A Day but we strive every day to make our app better.",
  },
];

export const INSTAGRAM_URL = "https://www.instagram.com/mileadayapp";
export const TIKTOK_URL = "https://www.tiktok.com/@mileadayapp";
