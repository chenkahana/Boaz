#!/usr/bin/env python3
"""Pack the verified MiniLM conversion for optional download. No app bundle, personal data, or credentials."""
import argparse
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

FILES = (
    'PageMemoryMiniLM.mlpackage/Manifest.json',
    'PageMemoryMiniLM.mlpackage/Data/com.apple.CoreML/model.mlmodel',
    'PageMemoryMiniLM.mlpackage/Data/com.apple.CoreML/weights/weight.bin',
    'tokenizer.json', 'tokenizer_config.json', 'UPSTREAM_MODEL.md',
)


def pack(source: Path, license_path: Path, output: Path) -> None:
    with ZipFile(output, 'x', compression=ZIP_DEFLATED, compresslevel=6) as archive:
        for name in (*FILES, 'LICENSE.txt'):
            data = license_path.read_bytes() if name == 'LICENSE.txt' else (source / name).read_bytes()
            if name == 'tokenizer_config.json':
                config = json.loads(data)
                if config.get('tokenizer_class') != 'PreTrainedTokenizerFast':
                    raise ValueError('Unexpected upstream tokenizer class')
                # Exact class override that passed the 40-case Swift parity probe; leaves weights/tokenizer.json intact.
                config['tokenizer_class'] = 'XLMRobertaTokenizer'
                data = (json.dumps(config, sort_keys=True, separators=(',', ':')) + '\n').encode()
            info = ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            info.compress_type = ZIP_DEFLATED
            archive.writestr(info, data, compress_type=ZIP_DEFLATED, compresslevel=6)
    digest = hashlib.sha256()
    with output.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    print(json.dumps({'compressedBytes': output.stat().st_size, 'sha256': digest.hexdigest()}))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--license', type=Path, required=True, help='Upstream Apache License 2.0 text')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    pack(args.source, args.license, args.output)


if __name__ == '__main__':
    main()
