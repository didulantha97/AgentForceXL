# Branding your PMS sites

For hotel admins. No code needed. Plan about 30 minutes. You can brand three sites: **Booking** (guests book rooms), **Customer Portal** (guests manage stays) and **Partner Portal** (vendors and owners).

## What to send us first

Send these before your onboarding session so we can apply the values we control (see "What we set for you"):

| Item                                             | Format                                                        |
| ------------------------------------------------ | ------------------------------------------------------------- |
| Logo                                             | PNG or SVG, transparent background, at least 400 px wide      |
| 3 colours                                        | Hex codes, for example `#193c36`                              |
| Corner roundness                                 | A pixel value: `0px` square, `7px` default, `16px` very round |
| Font names                                       | One font name per field, no commas (see Fonts)                |
| Hero image (booking) and landing image (portals) | JPG or WebP, at least 1600 px wide, under 500 KB              |

## Where you change it

Open **Experience Builder** for the site, then **Theme** (paintbrush icon). Change values, then **Publish** (see the last section). Repeat for each site: each site has its own theme.

## The three colours and the radius

| Theme setting                                        | What it changes                                                                 |
| ---------------------------------------------------- | ------------------------------------------------------------------------------- |
| Primary accent colour (`PrimaryAccentColor`)         | Buttons, links, highlights, status accents. This is your brand colour.          |
| Background colour (`BackgroundColor`)                | The page background behind the cards.                                           |
| Text colour (`TextColor`)                            | Body text and headings.                                                         |
| Button corner radius (`ButtonBorderRadius`)          | How round buttons are. Set the large and small button radius to the same value. |
| Form field corner radius (`FormElementBorderRadius`) | How round input boxes are.                                                      |

Tip: keep strong contrast between text and background, and make sure white text is readable on your accent colour.

## Fonts

Each font field takes **one font name only**: type `DM Sans`, not `DM Sans, Arial, sans-serif`. Do not add commas, quotes or fallbacks; the site adds fallbacks itself.

- Body font: the `BaseFont` field.
- Heading font: the `Heading...Font` fields (extra large to extra extra small). Use the same name in all of them.

The packaged fonts (DM Sans and Manrope) always work. Other fonts only show if they are installed by your browser, so ask us before using one.

## Logo

The header on the PMS pages (`pmsSiteShell`) shows your logo image when you give it a link, and your **brand name as text** when you do not.

1. Get a public link to the image. Either upload it to **CMS / Content** (Experience Builder > Settings > CMS) or to **Files** in Salesforce and publish it, then copy its address (a site-relative path such as `/sfsites/c/...` also works). Or use a static link on your own website.
2. In Experience Builder click the header (theme layout), then paste the link into **Logo URL (https)**. Only `https://` links and site-relative `/paths` are accepted. `http://`, `javascript:` and other links are ignored and the brand name text is shown instead.
3. Fill **Logo description** with the text for screen readers. If left empty, the brand name is used.
4. The logo is shown at most 40 px high and keeps its proportions. Repeat for each site, then **Publish**.

The **Theme > Site Logo** (`SiteLogo` / `_SiteLogoUrl`) setting is separate and does not change the PMS header.

## Hero and landing images

The Booking hero (`pmsBookingHero`), the portal landing page (`pmsLandingPage`) and the sign-in page (`pmsAuthLayout`) take a **link to an image (URL property)**. They do not have a CMS image picker.

1. Upload the image somewhere public that serves it over `https://` (for example your own website media library, or a CMS channel's public link). Links starting with `http://` or `data:` are ignored.
2. Copy the full image address.
3. In Experience Builder click the hero or landing section, then paste it into **Hero image URL (https)** (booking) or **Image URL (https)** (landing page). On the landing page also fill **Image description** for accessibility.
4. If the box is left empty, the booking hero shows a gradient in your accent colour and the landing page shows a plain placeholder panel.

## Settings per site

### Booking site

| Setting                                           | What it changes                                                               |
| ------------------------------------------------- | ----------------------------------------------------------------------------- |
| Theme: accent, background, text colours           | Buttons, page background and text across the booking flow                     |
| Theme: button / form radius                       | Roundness of buttons and fields                                               |
| Theme: fonts                                      | All booking text                                                              |
| Header: Brand name, Subtitle, Footer text         | Text in the header and footer                                                 |
| Hero: Hero image URL, Headline, Subtitle, Eyebrow | The picture and message at the top of the booking page                        |
| Hero: Accent colour (optional)                    | Overrides the accent on this component only. Leave empty to follow the theme. |
| Booking component: Heading, Intro                 | Title and sentence above the search form                                      |

### Customer Portal

| Setting                                                                   | What it changes                                  |
| ------------------------------------------------------------------------- | ------------------------------------------------ |
| Theme colours, radius, fonts                                              | Every portal page (bookings, invoices, requests) |
| Header: Brand name, Subtitle, Footer text                                 | Header and footer text                           |
| Landing page: Image URL, Image description, Headline, Text, button labels | The public home page before sign-in              |
| Sign-in page: Image URL, Headline, Text                                   | The login and set-password screens               |
| Component Accent colour (optional)                                        | Per-component override of the theme accent       |

### Partner Portal

| Setting                                                    | What it changes                                    |
| ---------------------------------------------------------- | -------------------------------------------------- |
| Theme colours, radius, fonts                               | Every partner page (work orders, owner statements) |
| Header: Brand name, Subtitle, Footer text                  | Header and footer text                             |
| Landing page: Image URL, Image description, Headline, Text | Public home before sign-in                         |
| Sign-in page: Image URL, Headline, Text                    | Partner login screens                              |

## What we set for you (not customer-editable)

We apply these during onboarding. Please do not change them:

- The navigation menus and which pages exist.
- Status and alert colours: success, warning, error and info.
- Fonts packaged with the product, and button, form and heading sizes, weights and spacing.
- Site URLs, login and guest-access settings, languages.
- Payment, invoice, email and PDF content and wording, and the hold time for unpaid bookings.
- The logo wiring and the full branding set file (`branding-set-template.json`).

## Onboarding template: `branding-set-template.json`

This is a copy of the standard branding set with placeholders (`{{...}}`) for us to fill in from your answers. Everything else in the file stays unchanged. One file is used per site.

| Placeholder                 | Fill with                                     | Example        |
| --------------------------- | --------------------------------------------- | -------------- |
| `{{CUSTOMER_NAME}}`         | Hotel name                                    | `Harbor Hotel` |
| `{{BRAND_COLOR}}`           | Accent hex                                    | `#193c36`      |
| `{{PAGE_BACKGROUND_COLOR}}` | Background hex                                | `#f6f4ef`      |
| `{{TEXT_COLOR}}`            | Text hex                                      | `#202723`      |
| `{{CORNER_RADIUS}}`         | Pixel value, used for buttons and form fields | `7px`          |
| `{{BODY_FONT}}`             | One font name                                 | `DM Sans`      |
| `{{HEADING_FONT}}`          | One font name, used in all heading fields     | `Manrope`      |
| `{{LOGO_CMS_KEY_OR_EMPTY}}` | CMS content key of the logo, or `""`          | `""`           |
| `{{LOGO_URL_OR_EMPTY}}`     | https logo URL, or `""`                       | `""`           |

Before use, replace every placeholder (no `{{` may remain) and keep the quotes.

## Publishing

1. In Experience Builder click **Publish** (top right). Choose **Publish Changes**.
2. Wait for the confirmation email or message, usually under a minute.
3. Open the live site in a private browser window to check colours, fonts and images. Phone and desktop both.
4. Changes made in Builder are not live until you publish. Repeat for each of the three sites.
