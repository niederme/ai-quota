"""Check which service artwork a built app contains.

The App Store build must hold no Claude or OpenAI logo at all. The owner's iOS
build and the direct Mac download must hold both, in the app and its widget.
See docs/service-logos.md.
"""
import subprocess

LOGOS = {'logo-claude', 'logo-openai'}


def catalog_logos(catalog):
    listing = subprocess.check_output(['/usr/bin/xcrun', 'assetutil', '--info', str(catalog)], text=True)
    return {name for name in LOGOS if f'"{name}"' in listing}


def bundle_logos(bundle):
    """Logos in this app or extension's own catalog, not in anything nested in it."""
    catalogs = [bundle / 'Assets.car', bundle / 'Contents/Resources/Assets.car']
    return set().union(*(catalog_logos(path) for path in catalogs if path.is_file()))


def require_no_logos(app):
    for path in sorted(app.rglob('*')):
        if not path.is_file() or path.is_symlink():
            continue
        found = catalog_logos(path) if path.name == 'Assets.car' else set()
        # Also catches a loose image, or a name left in code or another catalog.
        data = path.read_bytes().lower()
        found |= {name for name in LOGOS if name.encode() in data}
        if found:
            raise RuntimeError(f'App Store build contains {", ".join(sorted(found))} in {path.relative_to(app)}. Do not upload it.')


def require_logos(bundles):
    for bundle in bundles:
        missing = LOGOS - bundle_logos(bundle)
        if missing:
            raise RuntimeError(f'{bundle.name} is missing {", ".join(sorted(missing))}; this build should show the real logos.')
