# Changelog

## Unreleased
- The license is now Apache License 2.0. Versions up to 1.1.0 stay under the MIT License.

## 1.1.0
- `identify()`, `logout()` and `setScreen()` called while the page is still loading are no longer lost.
- A page that failed to load, or whose process iOS ended, is loaded again.
- Links to other sites and apps open outside the panel, also while it is closed.
- The unread badge and the launcher keep the right side when the settings change.
- Includes everything listed under 1.0.3 and 1.0.4, which were not published.

## 1.0.4
- `identify()` and `logout()` for logged-in users (name, mobile, email, national code, custom data, signed with HMAC).

## 1.0.3
- `setScreen()` shows operators which app screen the user is on.

## 1.0.2
- Documentation for users.

## 1.0.0
- First release.
