# Dear Diary

A private, password-protected daily diary you host yourself. Each person gets their own diary with a name, a password, a password hint and a cover colour. Only the admin can add people, and the admin can see who opened each diary and when.

## The files

| File | What it is | Upload to GitHub? |
|---|---|---|
| `index.html` | The whole website: sign-in, diary, admin | Yes |
| `config.js` | Your Supabase values and the Google switch | Yes |
| `setup.sql` | Creates or upgrades the database. Run in Supabase | Optional |
| `README.md` | This guide | Optional |

None of the files contains a password, so a public repository is fine.

## Try it first (no setup)

Open `index.html` in your browser. It starts in demo mode and saves only in that browser.

- Diary: name `Demo`, password `demo`
- Admin: add `?admin=1` to the address, password `admin`

## Put it online

### 1. Create the database (about 5 minutes)

1. Go to [supabase.com](https://supabase.com), sign up and create a new project. The free plan is enough.
2. Open **SQL Editor**, start a new query, paste everything from `setup.sql` and press **Run**.
3. In the same editor, run this one line with your own admin password (at least 8 characters):

   ```sql
   select diary.set_admin_password('choose-a-long-password');
   ```

   Run the same line again any time you want to change the admin password.

**Already ran an earlier `setup.sql`?** Run this new one over it. It upgrades the database and keeps every diary, entry and photo.

### 2. Connect the website

1. In Supabase, open **Project Settings** and find the API keys.
2. Copy the **Project URL** and the **Publishable key** (on older projects it is called the **anon public** key).
3. Paste both into `config.js`.

Never use the **Secret** or **service_role** key. The publishable key is meant to be public.

### 3. Publish on GitHub Pages

1. Create a new **public** repository on GitHub. (Pages on a private repository needs a paid GitHub plan.)
2. Upload `index.html` and `config.js` as loose files, not inside a zip.
3. Open **Settings > Pages**, choose **Deploy from a branch**, pick `main` and `/ (root)`, and save.
4. After a minute your site is live at `https://YOUR-USERNAME.github.io/YOUR-REPO/`.

## Using it

**Add a diary (admin only).** Open `https://YOUR-SITE/?admin=1`, enter the admin password, and fill in a name, a password and a hint. Send the person their link and their password.

**Open your diary.** There are two ways:

- The plain site address asks for your name and password.
- Your own link (`?d=Your Name`) asks only for the password and shows the hint.

**Write.** One page per day. The page saves by itself a moment after you stop typing, and there is a Save button too. Pick a mood, add a title, add emoji, and add up to 10 photos per day. Each mood has its own colour, which tints the page and the calendar, so a month becomes a picture of how it went. The ribbon takes you back to today.

**Choose a cover.** Press **Cover** inside your diary and pick Emerald, Sapphire, Ruby, Plum, Peacock or Saffron. People you share the diary with see your colour too.

**Share your diary.** Press **Share** and copy the link for readers. A reader gives their name and the diary's password, sees the hint, and gets the diary for reading only.

## The visitor log (admin)

The admin page has a section called **Who opened the diaries**. Pick one diary or all of them. It shows:

- how many visits there were and by how many people
- each person: their name, how many times they came, and their last visit
- **Show every visit** for the exact date and time of each visit
- how each visit happened: the owner's link, the reading link, or "opened the link, did not sign in"

A visit is written down the moment someone opens a diary's link, even if they never enter the password. Someone who never signs in appears as an unnamed visitor with their browser and device type (for example "Chrome on Android"). If they sign in later from the same browser, their earlier visits are filed under their name.

What the log does not do:

- It cannot see who someone is unless they say so. A website cannot read a visitor's Google account on its own. Readers either type a name, which is not checked, or sign in with Google (see below), which is.
- It does not store IP addresses or locations. People are told apart by a random id kept in their browser, so the same person on a phone and a laptop can show up twice until they give a name.
- Visits less than half an hour apart from the same browser count as one visit.

Every diary link shows the line "Visits to this diary are noted for its owner", so visitors know.

## Optional: readers sign in with Google

Turn this on if you want verified names. Readers who open a reading link must then press **Continue with Google** before they can enter the password, and the admin log shows their Google name and email with a **Google** chip. This also covers people who sign in with Google but never enter the password.

This part is built to Supabase's documented sign-in flow, but it has only been tested against a simulated sign-in, not a live Google account. Test it once with your own account after setting it up.

1. **Google Cloud Console.** Create a project, open **Google Auth Platform > Clients**, create an **OAuth client ID** of type **Web application**.
   - Under **Authorized JavaScript origins** add your site's origin, for example `https://YOUR-USERNAME.github.io`.
   - Under **Authorized redirect URIs** add the callback URL shown on Supabase's Google provider page. It looks like `https://YOUR-PROJECT.supabase.co/auth/v1/callback`.
   - Save the **Client ID** and **Client secret**.
2. **Supabase > Authentication > Providers > Google.** Switch it on and paste the Client ID and Client secret.
3. **Supabase > Authentication > URL Configuration.** Set **Site URL** to your full site address, for example `https://YOUR-USERNAME.github.io/YOUR-REPO/`, and add the same address under **Redirect URLs**.
4. In `config.js` change `googleSignIn: false` to `googleSignIn: true` and upload it again.

Google sign-in applies to the reading link only. The owner's link and the plain sign-in page never ask for it.

## Things to know

- **The free Supabase plan pauses a project after a week with no activity.** Nothing is lost. Open the Supabase dashboard and press **Resume project**.
- **You own the database, so you can see what is stored in it.** Passwords are stored only as scrambled hashes, but diary text and photos are readable from the Supabase dashboard by whoever owns the project. Tell the people you add.
- **The admin page shows who opened a diary, not what is written in it.** Reading a diary on the site always needs that diary's password.
- **Readers use the same password as the owner.** "Reading only" is enforced by the website. Only share the password with people you trust.
- **Ten wrong passwords in 15 minutes locks that diary's sign-in for 15 minutes.** This slows down guessing.
- **A forgotten password is fixed by the admin:** Admin page > **Change password or hint**. The entries stay.
- **GitHub's guidance says Pages sites are not meant for sensitive transactions such as sending passwords.** Here the password never goes to GitHub; it travels over HTTPS straight to Supabase. If that matters to you, the same two files work unchanged on Netlify, Cloudflare Pages or Vercel.

## If something doesn't work

| What you see | What to do |
|---|---|
| A gold "Demo mode" bar on the live site | `config.js` still has the placeholder values, or was not uploaded |
| "The database isn't set up yet, or is an older version" | Run the current `setup.sql` in the SQL Editor. Also check in Project Settings that the Data API is on and the `public` schema is exposed |
| "Supabase refused the key" | Copy the publishable key again into `config.js` |
| "No admin password has been set" | Run the `select diary.set_admin_password('...')` line |
| "The diary's database isn't answering" | The project is probably paused. Resume it in the Supabase dashboard |
| Google sign-in returns to the wrong page or shows an error | Check that the Site URL and Redirect URL in Supabase match your site address exactly, and that the redirect URI in Google matches Supabase's callback URL |
