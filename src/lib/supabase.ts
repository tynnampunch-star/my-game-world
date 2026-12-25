import { createClient } from "@supabase/supabase-js";
const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const anonKey = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;
export const isSupabaseConfigured = Boolean(url && anonKey);
export const supabase = isSupabaseConfigured ? createClient(url!, anonKey!) : null;
export type Game = {
  slug: string;
  title: string;
  tagline: string | null;
  description: string | null;
  category: string;
  min_players: number;
  max_players: number;
  status: string;
  cover_image_url: string | null;
};
export async function loadPublishedGames(): Promise<Game[]> {
  if (!supabase) return [];
  const { data, error } = await supabase.from("games")
    .select("slug,title,tagline,description,category,min_players,max_players,status,cover_image_url")
    .in("status", ["published", "coming_soon"])
    .order("sort_order");
  if (error) throw error;
  return (data ?? []) as Game[];
}
