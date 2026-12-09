<!-- DRAFT 2026-12-08: have someone who knows licences read this before it goes public. -->

# Contributing to Tsubasa

Thanks for helping. Bug reports, fixes and new features are all welcome. For anything large, open
an issue first so we can agree on the shape before you spend time on it.

## Building

See `README.md` and `chromium/README.md`. The first Chromium build takes several hours and about
100 GB of disk; after that, most changes to Tsubasa's own code rebuild in minutes.

## Licensing your contribution

Tsubasa is licensed under the GNU GPL version 3 with an additional permission that allows it to be
distributed through app stores such as Apple's App Store (see `LICENSE` and
`APP-STORE-EXCEPTION.md`).

By submitting a contribution (a pull request, patch or any other change) to this project, you
agree that:

1. Your contribution is licensed under the GNU GPL version 3 **together with the additional
   permission in `APP-STORE-EXCEPTION.md`**, on the same terms as the rest of Tsubasa.
2. You have the right to license it that way. That is, you wrote it yourself, or it comes from a
   source whose licence allows it, and you say which source in the pull request.
3. You certify the Developer Certificate of Origin 1.1 (https://developercertificate.org/) for your
   contribution. Show this by adding a `Signed-off-by: Your Name <you@example.com>` line to each
   commit (`git commit -s`).

You keep the copyright in your contribution. You are not asked to assign it to anyone.

### Code from elsewhere

Do not copy code under a licence that conflicts with the app-store permission, such as GPL code
from another project, into Tsubasa's own source, unless its authors have granted the same
permission. Code under permissive licences (MIT, BSD, Apache 2.0, ISC) is fine. Keep its licence
notice and add it to `NOTICE`. If you are unsure, ask in the issue first.

## Style

- Rust: `cargo fmt` and `cargo clippy` clean.
- Chromium patches: quilt patches in `chromium/patches/tsubasa/`, refreshed with `quilt refresh`;
  keep each patch to one feature.
- One change per pull request, with a description of what it does and how you checked it.
