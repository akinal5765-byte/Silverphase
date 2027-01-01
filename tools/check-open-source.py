#!/usr/bin/env python3
"""Check source-release notices and provenance; does not certify asset rights."""
from pathlib import Path
import hashlib
import json
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = Path('modern_UI/Spektrafilm/Spektrafilm/Resources/Licenses')
errors = []
product = ROOT / 'engine/resources_product'
provenance = json.loads((product / 'UPSTREAM.json').read_text())
adoption = provenance['experimental_film_adoption']
notice = adoption['notice']


def require(condition, message):
    if not condition:
        errors.append(message)


for source, destination in [
    ('license/LICENSE', 'COPYING'),
    ('license/LICENSE', BUNDLE / 'Silverphase-GPL-3.0.txt'),
    ('license/SPEKTRAFILM_LICENSE.txt', BUNDLE / 'Profiles-and-LUTs-CC-BY-SA-4.0.txt'),
    ('engine/third_party/metal-cpp/LICENSE.txt', BUNDLE / 'metal-cpp-Apache-2.0.txt'),
    ('engine/resources_product/NOTICE.md', BUNDLE / 'SpektraLab-BW-PROFILES-NOTICE.md'),
    ('engine/resources_product/CINESTILL_NOTICE.md', BUNDLE / 'SpektraLab-CINESTILL-NOTICE.md'),
    (product / notice, BUNDLE / notice),
    (product / 'NEGS-PROFILES-NOTICE.md', BUNDLE / 'NEGS-PROFILES-NOTICE.md'),
    ('license/Colour-BSD-3-Clause.txt', BUNDLE / 'Colour-BSD-3-Clause.txt'),
    ('license/CC-BY-SA-4.0.txt', BUNDLE / 'Silverphase-Artwork-CC-BY-SA-4.0.txt'),
    ('license/ARTWORK.md', BUNDLE / 'Silverphase-Artwork-NOTICE.md'),
    ('license/DATA-SOURCES.md', BUNDLE / 'Runtime-Data-SOURCES.md'),
]:
    a, b = ROOT / source, ROOT / destination
    require(a.is_file() and b.is_file() and a.read_bytes() == b.read_bytes(),
            f'Licence/notice missing or different: {destination}')

subprocess.run([sys.executable, str(ROOT / 'tools/inventory-release-data.py'), '--check'], check=True)
subprocess.run([sys.executable, str(ROOT / 'tools/inventory-release-media.py'), '--check'], check=True)

subprocess.run([sys.executable, str(ROOT / 'tools/stock-artwork.py'), '--web'], check=True)

for name, expected in provenance['sha256'].items():
    path = product / name
    require(path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == expected,
            f'Product provenance mismatch: engine/resources_product/{name}')

# Follow the shared runtime artwork lookup, including public profile aliases.
resources = ROOT / 'modern_UI/Spektrafilm/Spektrafilm/Resources'
stocks = json.loads((resources / 'StockCatalog.json').read_text())['stocks']
require(not list((ROOT / 'engine/resources/profiles').glob('*_experimental.json')), 'Retired experimental profile data is present')
require(all(not stock['id'].endswith('_experimental') for stock in stocks), 'Retired experimental stock is in the catalog')
adopted = set(adoption['profiles'])
adopted_ids = {Path(name).stem for name in adopted}
require(len(adopted_ids) == 29 and adopted_ids == {s['id'] for s in stocks if s['id'].endswith(adoption['id_suffix'])},
        'Experimental imports and catalog differ')
for stage, group, count in [('filming', 'negs_datasheet_films', 23), ('printing', 'negs_datasheet_prints', 5)]:
    profiles = provenance[group]['upstream_profile_sha256']
    ids = {Path(name).stem for name in profiles}
    require(len(ids) == count and ids == {s['id'] for s in stocks if s['id'].endswith('_negs') and s['stage'] == stage},
            f'Negs import and catalog differ for {stage}')
    require(all(name in provenance['sha256'] for name in profiles), 'Missing adapted Negs profile hash')
cover_directory = resources / 'FilmCovers'
artwork_files = json.loads((cover_directory / 'StockArtwork.json').read_text())['files']
adopted_covers = {str((cover_directory / artwork_files[sid]).relative_to(ROOT)) for sid in adopted_ids}
workflow_manifest = ROOT / 'modern_UI/design/film-artwork/generated-workflow-manifest.json'
for item in json.loads(workflow_manifest.read_text()).get('items', []):
    if 'file' in item:
        require((cover_directory / item['file']).is_file(), f'Missing generated workflow artwork: {item["file"]}')

readme = (ROOT / BUNDLE / 'README.txt').read_text()
for phrase in ('Hanze Qiu', 'Andrea Volpato',
               'https://github.com/akinal5765-byte/Silverphase',
               'https://github.com/JamesQiu2005/SpektraLab',
               'https://github.com/andreavolpato/spektrafilm'):
    require(phrase in readme, f'Bundled credit/source link missing: {phrase}')

# Include new candidate source files, but never ignored private/build files.
result = subprocess.run(['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z'],
                        cwd=ROOT, check=True, capture_output=True)
# A checkout may contain intentional deletions not yet marked in the index.
paths = {name for name in result.stdout.decode().rstrip('\0').split('\0')
         if (ROOT / name).exists() or (ROOT / name).is_symlink()}
retired = re.compile('fotu' + r'[-_ ]?film', re.IGNORECASE)
private_suffixes = {'.p12', '.pfx', '.pem', '.key', '.mobileprovision', '.arw', '.nef', '.dng', '.spektrapair'}
text_suffixes = {'.md', '.txt', '.json', '.py', '.swift', '.cpp', '.hpp', '.h', '.metal',
                 '.sh', '.pbxproj', '.plist', '.cff', '.yml', '.yaml', '.toml', '.xml'}
# Allow the reviewed, hash-checked import while retaining the guard against
# reintroducing historical research files or private source assets.
approved_import = {f'engine/resources_product/{name}' for name in adopted} | adopted_covers | {
    str((product / notice).relative_to(ROOT)),
    'engine/resources_product/NEGS-PROFILES-NOTICE.md', str(BUNDLE / 'NEGS-PROFILES-NOTICE.md'),
    'engine/resources_product/UPSTREAM.json',
    'engine/resources_product/neutral_print_filters.json',
    'license/DATA-SOURCES.md',
    'license/media-inventory.json',
    'docs/site/media-provenance.json',
    'tools/check-open-source.py',
    'tools/stock-artwork.py',
    'modern_UI/design/film-artwork/generated-stock-covers-v2-manifest.json',
    'modern_UI/Spektrafilm/Spektrafilm/Resources/FilmCovers/StockArtwork.json',
    'README.md', 'README.en.md', 'AGENTS.md', 'ARCHITECTURE.md', 'LICENSES.md',
    'docs/README.md', 'docs/LOCAL-MATERIALS.md', 'docs/showcase/README.md',
    'modern_UI/Spektrafilm/releases/1.3.0.md',
    'modern_UI/Spektrafilm/releases/1.3.1.md',
    'modern_UI/Spektrafilm/README.md',
    'modern_UI/Spektrafilm/VALIDATION.md',
    'ios/releases/1.3.0.md',
    'ios/releases/1.3.1.md',
    'ios/Silverphase/Sources/EditorDesign.swift',
    'ios/Silverphase/Sources/MaterialChooser.swift',
    'ios/Silverphase/Sources/MobileCamera.swift',
    'ios/Silverphase/Sources/SilverphaseApp.swift',
    'engine/src/core/curves.cpp', 'engine/src/core/curves.hpp', 'engine/src/core/params.cpp',
    'engine/src/pipeline/pipeline.cpp',
    'engine/tests/fotufilm_dir_edges.py',
    'engine/tests/test_fotufilm_dir_edges.py',
    'modern_UI/design/film-artwork/generated-fotufilm-packaging-manifest.json',
    str(BUNDLE / notice),
    str(BUNDLE / 'Runtime-Data-SOURCES.md'),
    'modern_UI/Spektrafilm/Tools/bundle-licenses.sh',
    'modern_UI/Spektrafilm/Tools/check-bundle-resources.sh',
    'modern_UI/Spektrafilm/Tools/gen-catalog.py',
    'modern_UI/Spektrafilm/Spektrafilm/Resources/StockCatalog.json',
    'modern_UI/Spektrafilm/Spektrafilm/Model/StockCatalogCore.swift',
    'modern_UI/Spektrafilm/Spektrafilm/Panels/Filmstrip.swift',
    'modern_UI/Spektrafilm/Spektrafilm/Windows/AboutWindow.swift',
    'modern_UI/Spektrafilm/SpektrafilmTests/StockListTests.swift',
    'modern_UI/Spektrafilm/Spektrafilm/Resources/Licenses/Profiles-and-LUTs-CHANGELOG.txt',
}
# The public 29-film adoption is reviewed and hash-checked above. Accept only
# the exact existing attribution, UI text, stock-ID tests and documentation
# lines below; a new or modified reference remains subject to the retired
# research guard. No file, private-input or profile checks are relaxed.
approved_reference_lines = {
    'modern_UI/Spektrafilm/releases/1.5.1.md': {
        '1fe84cb5f0cd3ec9d4730edfdb7c86967c3735236ceaf22c11633f0a09730bdd',
        'e13901865eb4e856093218b4f783066cab0eb0ef8e8a563409d0f5274c145dbb',
    },
    'ARCHITECTURE.zh-CN.md': {
        'd278acee5cc5430d42b0cc98a0f9924e3cb899eefdfef407941ae88682288c50',
    },
    'LICENSES.zh-CN.md': {
        '3b0d2c0d36f539c7b799bafd6736f5e9f0cdcde78f4a275845d8756db59b1da1',
    },
    'docs/LOCAL-MATERIALS.zh-CN.md': {
        '5c401fc5a80562d2cf364b6898e15d10cbd2f886f0591eb5ba47d3f185e63a03',
    },
    'docs/showcase/README.zh-CN.md': {
        '31a11229f755410ef2f5aa5e9b2ab2d06dfbd0685542922acf81b457f439db94',
        '420e37760af5a723a3076e14265fb02c1ba2e43f6358be640dd001130710487d',
        '7f659058f6a4d5568d5a1b30bf4aa86c012c7d1a74ad15f78c9edbab8357c2e8',
        '846bc5b1c18ff71633519da0986fd5796120673aa8a2e61771af50af1e9614e8',
        '956762176a1f050eb8197cf9a9903c968996c4814bf94851f32d892552fad492',
        'dcc49b9deee075d12a4c72c544c13b86a2be0ccd5aba1598517d0aba22b74cab',
        'ef1da9bc18ad5dbac251e12c8e02e4aea8f05a5f3f065b293d03513d49e70592',
    },
    'ios/DESIGN.en.md': {
        'e9a9b18d8fa350862f2d5bf465bf90229bec3032721bfc289fbc5dd62a55675e',
    },
    'ios/DESIGN.md': {
        '476a74b498a67ed4c43c5aec42998da3b57c94e81e1f43e7d75623a412d5b39b',
    },
    'ios/Silverphase/Resources/MobileCopy/de.lproj/MobileCopy.json': {
        '4616d653d7b92d74a15e39242c85065e672d19db695185a13f174bf6a0291b45',
        '7fc4874d92001ad27e31a3c1aa1f2b70f4f6f7fcd0074efdad1728709b315ca8',
    },
    'ios/Silverphase/Resources/MobileCopy/es.lproj/MobileCopy.json': {
        '49eeb12af9489e6f1c8c7c64608ae144e307d625fe8f5e5b0c7fe84b00218415',
        '9ca11e5d3c1304ff3cf03c920a0548161eac1e95dd84c3397dbb8aa8b89ae5f6',
    },
    'ios/Silverphase/Resources/MobileCopy/fr.lproj/MobileCopy.json': {
        'a151d67a12c556311eb03ce89efa38e3b524ce8e265f4d6ece4dee38c0d78668',
        'd31b1edafb6dfc01af10c1c18495764f5e253c26f22b28bd1a8522d52d74eafd',
    },
    'ios/Silverphase/Resources/MobileCopy/ja.lproj/MobileCopy.json': {
        '87cb6acec998fa1314c390810df27d74907a41764af0974b9ace7b193b97bad8',
        'b06c115ef206a32e7c0566bc386c759728cec7e72b6273b17608a7026e68ddc1',
    },
    'ios/Silverphase/Resources/MobileCopy/ko.lproj/MobileCopy.json': {
        'c3feea7d493b8e1fab70584d12afdcdeb0a6972d478e5f9bbad342fe2508ba82',
        'cbe8d19007ddf05f77244c61ef26c9cbc47934ec6a74390b567c0accf991fa3b',
    },
    'ios/Silverphase/Sources/MobileLibraryChecks.swift': {
        '7a99efc6adab17ec280c0aeadb780418b4d0af0b9fa7e5599e378f6e0a8c71f6',
    },
    'ios/Silverphase/Tools/mobile-l10n-inventory.swift': {
        '5e315a3dca71adf9bcfd7d414dd6da204ef79e3bcb2886bbec6ff4b812685852',
    },
    'ios/Silverphase/UITests/PhotoImportTests.swift': {
        '42e796b7477de88c9a519432ec09bdc749765878531838f3e30922326a219188',
        '449c8468af2e4e49b6679060e1489b348d3a1e23530bbf0e52da6a736afe13d6',
        '58b1e9fd84a6c0772903d845f041cac1399daae7b5ebafa3382215e39129ac9c',
        '6a3668bd74b27bdd9849e330e71b65c2ecbba27d2a5e06b413bc9fa6e539442b',
        'b74d04835363aea78591d698f0180c3abd9b6157eeb205bd1b5e1f0c745892ac',
        'c10408eccbeb6482d10efabfa6d0850fbf77da9b7e86fac48584acd0ca634a69',
        'db7d3c94cd7a71f1298f2cd6fec3a74b7b30988c2a280f8c3b9dade0f0d08b6f',
    },
    'modern_UI/Spektrafilm/README.en.md': {
        '3d76c19a51b0ddb4821693318e233f9a01765ed6900320fe147cb356eea925ba',
    },
    'modern_UI/Spektrafilm/Spektrafilm/Resources/DesktopCopy/de.json': {
        '6083b4fd59d704c05ed9abe5a658d080df8e9d0634d3a5e6f371ee8000f29e00',
        'f4d0d8858f4943fece1e2f7d088bff895e1fbe621aea8dead7894d9e69a3142c',
    },
    'modern_UI/Spektrafilm/Spektrafilm/Resources/DesktopCopy/es.json': {
        '2736f14cd85238fe9b273994003994d6b1c749de0c3b962d78c271b37f1b853f',
        'afa8773d2ada039c5e4cfc60a8d511127f0b8b83d6276e7d116095ebf5ee0a17',
    },
    'modern_UI/Spektrafilm/Spektrafilm/Resources/DesktopCopy/fr.json': {
        '061b7d4c0976c55fa92f8d90351da7d2b318aeb1e3e083eb267bfc4a0248f802',
        '732558452d67b9e9d29990653ae532dad173cdcbbdba5ce7dba5ca20e483f763',
    },
    'modern_UI/Spektrafilm/Spektrafilm/Resources/DesktopCopy/ja.json': {
        'a8df3855546da9abe7f2a7b80d13d6f960631ff0e078fb674c25dcbb87ad521b',
        'dd837d904a21a45fdfc7c5b22d22fb9d5767592707de3428342efb218cce610c',
    },
    'modern_UI/Spektrafilm/Spektrafilm/Resources/DesktopCopy/ko.json': {
        '2c306c9f4f04534550203da4ed11b5a67756737f34303ab80986a3451ce923a5',
        '37f4da0636dcec1f8380a3307017f0c256de62acaafa135b49a9569505692030',
    },
    'modern_UI/Spektrafilm/Spektrafilm/Resources/DesktopCopy/source.json': {
        '8d5b796b29b88ab16cd4863eb4bdd99301aa6dd844def06de62c2e744e7e8cb2',
        'c571410210ff7ffd4ee02136dae87f27ce072d6c377da0cdc45e4327c561811a',
    },
    'modern_UI/Spektrafilm/SpektrafilmTests/SettingsClipboardTests.swift': {
        '1b25d133bc84dcf2c4fa8d157addabfab2a8e07a3aa5598dadc5770a0aafa806',
        '4a3495cdb691ae06d24f70c907fe480999e5c5c85c7c461268c43e42d5b80ee8',
        '6b5a05f124853245f9e0515e875812d1057eb4b5d5b0ea0e85e6f26438e7a372',
        '8393cfd1eae10f701f590fd3030261f50445600d3f5f8aa707940b821d26172b',
        'c1365cc18661acc7360967442a03db36efb3880e4ca23ddf13806db3a336524f',
        'c14c2c9665d42e001ce9959e9195f8d886d49356205fedd11fb7706dc2b7defb',
        'ea1a3f9f0b16085f3c46485d67b32f39c85c99b41cb4a67203a37e92d205cc56',
    },
    'modern_UI/Spektrafilm/VALIDATION.en.md': {
        '1fa1547dba43b22257cef1275cfe7da1227cf117b98ed55046454dd70e394532',
        '1fd43db4eeeaf26ba3a1fe7e15cef9a22bad7cdad0037755027f6b086dfd1cb4',
        '344a93c56f88f2d9a4c7471ec8049bc71dcb741d1ea94c2d971fb58fab7fe841',
        '3df95e20f3f4f829495b1178410e9f6196a7664a1e8d5748d8a8da36edd695fb',
        '7c873e35330ef69972e343051d6dce9ba9bbfe6826d547ecda2a71942e81c37e',
        '91800eb3915f555fcf38dda52d31271f662cf35928b783063460f593808b145a',
        'a4e71805c518caae4d90317e7ddfa3c250e7f487e34a75e28ea12c86a5e67d91',
        'a748cad8eb4b1ee6cf524e94505c508d49b051f8c4e0a77668e6ba7f1670a76f',
        'af6c76670112ae08d0c8747611219b074107581426ed2b645183101bf97fd55f',
    },
    'performance/DIGITAL-SCAN-LAB-16-2026-12-17.md': {
        'e89899ac266270ef8521d812069b818b5a64740755bd709c0e44a88199e99bcd',
    },
}
for name in sorted(paths):
    path = ROOT / name
    if name not in approved_import:
        require(not retired.search(name), f'Retired research filename: {name}')
    require(path.suffix.lower() not in private_suffixes and path.name != '.env',
            f'Private input/signing file needs review: {name}')
    if name not in approved_import and path.is_file() and not path.is_symlink() and path.suffix.lower() in text_suffixes:
        body = path.read_text(errors='replace')
        refs = [line for line in body.splitlines() if retired.search(line)]
        reviewed_hashes = approved_reference_lines.get(name, set())
        require(all(hashlib.sha256(line.encode('utf-8')).hexdigest() in reviewed_hashes for line in refs),
                f'Retired research reference: {name}')

if errors:
    print('\n'.join(f'FAIL: {error}' for error in errors))
    sys.exit(1)
print(f'PASS: notices, product hashes, credits, {len(stocks)} catalog materials and {len(paths)} candidate source paths checked.')
print('Asset rights and historical secret scanning remain separate release reviews.')
