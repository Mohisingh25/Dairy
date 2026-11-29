// Dear Diary: connection settings.
//
// Paste your two values from Supabase here (Project Settings > API keys):
//   supabaseUrl  looks like  https://abcdefghijklmnop.supabase.co
//   supabaseKey  is the "Publishable key" (starts with sb_publishable_)
//                or, on older projects, the "anon public" key.
//
// Both values are meant to be public, so it is safe to keep this file on GitHub.
// Never paste the "Secret" or "service_role" key here.
//
// While these are left as they are, the site runs in demo mode and saves
// only in your own browser.
//
// googleSignIn: set to true only after you have switched on the Google
// provider in Supabase (the README explains how). Readers who open a shared
// reading link must then sign in with Google first, and the admin sees their
// Google name and email in the visitor log.

window.DIARY_CONFIG = {
  supabaseUrl: "https://YOUR-PROJECT.supabase.co",
  supabaseKey: "YOUR-PUBLISHABLE-KEY",
  googleSignIn: false
};
