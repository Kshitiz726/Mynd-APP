# App Store Connect privacy answers

Written for: Anj, to fill in App Store Connect → App Privacy by hand.

These must match `ios/Runner/PrivacyInfo.xcprivacy`, line for line. A mismatch
between the manifest and the questionnaire is itself a flag, and it is one of
the easiest things for a reviewer to check mechanically.

Path: **App Store Connect → your app → App Privacy → Edit**.

---

## 1. Data collection

> Do you or your third-party partners collect data from this app?

**Yes.**

---

## 2. Which data types

Tick exactly these eight. For every one of them the follow-up answers are the
same, which is what makes this quick:

- **Used for Tracking:** No
- **Linked to the User's Identity:** Yes
- **Purpose:** App Functionality (only)

| Section in ASC | Data type | Why it is collected |
|---|---|---|
| Contact Info | **Email Address** | Google or Apple sign-in |
| Contact Info | **Name** | Display name on the profile and in focus rooms |
| Identifiers | **User ID** | The account every other row hangs off |
| User Content | **Photos or Videos** | The profile picture |
| User Content | **Other User Content** | Coach messages, notes, tasks, goals, memory entries |
| User Content | **Audio Data** | Voice notes to the coach, transcribed and not kept as audio |
| Health & Fitness | **Health** | Mood and energy tracking |
| Purchases | **Purchase History** | The server keeps each account's subscription: plan, status, period end, Apple transaction id |

**Health is the one not to skip.** A record of how somebody's mental health is
going is health data. Filing it under "Usage Data" would understate it, and it
is the category a reviewer of a mental-health app will look for.

---

## 3. Do NOT tick these

Each of these has a specific reason to be absent. If you tick one, the manifest
and the questionnaire disagree.

| Do not tick | Why |
|---|---|
| **Precise Location** / **Coarse Location** | The app no longer asks for location at all. The geolocator dependency and both `NSLocation*UsageDescription` strings were removed in build 27; no location API is called anywhere. |
| **Contacts** | Mail is read over IMAP on the device. No address book is uploaded. |
| **Usage Data**, **Product Interaction**, **Advertising Data** | No analytics, ads or attribution SDK exists in the project. |
| **Diagnostics**, **Crash Data**, **Performance Data** | No crash or performance SDK exists in the project. |
| **Sensitive Info** | Apple scopes this to race, sexual orientation, disability, religion, political opinion, biometric and union membership. The app does not ask for any of them. Mood goes under Health, above. |

---

## 3a. Calendar and Gmail are described, not declared

The app can read one phone calendar and, if the person connects Gmail with an
app password, their inbox. Both are read **on the device** and the titles or
the sender, subject and opening lines are sent to Groq only for the one coach
turn that asked about them. Our server never receives or stores either, and
the Gmail app password lives in the device keychain only.

Apple defines "collect" as transmitting data off the device in a way that lets
you or a partner keep it longer than needed to answer the request in real time.
A single real-time processor call that is not retained does not meet that, so
**Emails or Text Messages** and a calendar entry under **Other User Content**
are not ticked. The privacy policy (sections 2, 4, 6 and 8, 16 December 2026)
describes both flows in full, which is what 5.1.1(i) asks for.

If the server ever stores mail or calendar content, add **Emails or Text
Messages** (linked yes, tracking no, App Functionality) to both the manifest
and the questionnaire in the same build.

---

## 4. Tracking

> Do you use data for tracking purposes?

**No.** The manifest declares `NSPrivacyTracking: false` with an empty
`NSPrivacyTrackingDomains`. Because the answer is no, the app does **not** need
`NSUserTrackingUsageDescription` or an App Tracking Transparency prompt, and it
correctly has neither.

**This is the one that got the app rejected on 10 December 2026.** The
questionnaire had **Email Address** marked *Used for Tracking: Yes*. Apple then
looked for an App Tracking Transparency prompt, found none (correctly, there is
nothing to track), and rejected under 5.1.2(i). Every data type above must say
*Used for Tracking: **No***. Check each one individually; the per-type answer
is separate from the top-level tracking question.

---

## 5. While you are in there

Two fields in **App Review Information** that this rejection cycle depends on:

- **Notes.** State plainly that the app sends coach messages to a third-party
  AI provider, that the provider is named on screen, and that the app asks
  permission before anything is sent and does not send anything if the person
  declines. Apple's letter asks for exactly this if the behaviour exists.
- **Support URL.** Must reach a page that exists and offers a route to a human.
  Point it at the page carrying the refund policy.

---

## 6. In-App Purchase is now live

Since build 24 the app sells OurMynd Pro through StoreKit, and the server
records each account's subscription (`subscriptions` table: tier, status,
interval, period end, `apple_original_transaction_id`). That is purchase
history linked to the user, so **Purchase History** is in the table above and
in the manifest. Same answers as every other row: linked yes, tracking no,
App Functionality only.
