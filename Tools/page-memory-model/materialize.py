#!/usr/bin/env python3
"""Build a local-only MiniLM Core ML candidate from a pinned, checksum-verified public checkpoint."""

import argparse
import gc
import hashlib
import os
from pathlib import Path
import shutil
import tempfile
import urllib.request

ORIGIN = 'https://huggingface.co/sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2'
REVISION = 'e8f8c211226b894fcb81acc59f3b34ba3efd5f42'
FILES = {
    'config.json': '6300193cb75e01cf80c96decef7187dfb33094d97cc1490b7ead6ff134476e4e',
    'model.safetensors': 'eaa086f0ffee582aeb45b36e34cdd1fe2d6de2bef61f8a559a1bbc9bd955917b',
    'tokenizer.json': '2c3387be76557bd40970cec13153b3bbf80407865484b209e655e5e4729076b8',
    'tokenizer_config.json': '5036ea374ffedd706e3bef33e2e0d6953cb868ef8a490e76e32ba0faa37a6b9b',
    'README.md': '1e98ea05b0de579fcaad3d625b62ea55647142ed674d5f5ebf1440e4bbbb6f23',
}


def verify(path: Path, expected: str) -> None:
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError(f'Upstream checksum mismatch: {path.name}')


def gather(source: Path, cache: Path | None) -> None:
    for name, checksum in FILES.items():
        path = source / name
        if cache is not None:
            shutil.copyfile(cache / name, path)
        else:
            with urllib.request.urlopen(f'{ORIGIN}/resolve/{REVISION}/{name}', timeout=120) as response:
                with path.open('xb') as stream:
                    shutil.copyfileobj(response, stream)
        verify(path, checksum)


def coreml(source: Path, dest: Path) -> None:
    # Transformers sees only files we already verified. Never import upstream remote implementation code.
    os.environ['HF_HUB_OFFLINE'] = '1'
    import coremltools as ct
    import numpy as np
    import torch
    from transformers import AutoModel

    class Float32LayerNorm(torch.nn.Module):
        """Keep epsilon and normalization parameters in the same dtype during MIL conversion."""
        def __init__(self, layer):
            super().__init__()
            self.shape = layer.normalized_shape
            self.weight = torch.nn.Parameter(layer.weight.detach().float(), requires_grad=False)
            self.bias = torch.nn.Parameter(layer.bias.detach().float(), requires_grad=False)
            self.epsilon = layer.eps

        def forward(self, value):
            return torch.nn.functional.layer_norm(value.float(), self.shape, self.weight, self.bias,
                                                  self.epsilon).type_as(value)

    def prepare(module):
        for name, child in list(module.named_children()):
            if isinstance(child, torch.nn.LayerNorm):
                setattr(module, name, Float32LayerNorm(child))
            else:
                prepare(child)

    class SentenceEncoder(torch.nn.Module):
        def __init__(self, bert):
            super().__init__()
            self.bert = bert

        def forward(self, input_ids, attention_mask):
            hidden = self.bert(input_ids=input_ids, attention_mask=attention_mask, return_dict=False)[0]
            weights = attention_mask.unsqueeze(-1).type_as(hidden)
            mean = (hidden * weights).sum(1) / weights.sum(1).clamp_min(1.)
            return torch.nn.functional.normalize(mean, p=2, dim=-1, eps=1e-6)

    torch.set_num_threads(2)
    bert = AutoModel.from_pretrained(source, dtype=torch.float16, local_files_only=True, trust_remote_code=False,
                                     attn_implementation='eager').eval()
    prepare(bert)
    ids = torch.zeros((1, 128), dtype=torch.int32)
    mask = torch.ones_like(ids)
    with torch.no_grad():
        traced = torch.jit.trace(SentenceEncoder(bert).eval(), (ids, mask), check_trace=False)
        if tuple(traced(ids, mask).shape) != (1, 384):
            raise ValueError('Unexpected MiniLM output dimensions')
    ct_inputs = [ct.TensorType(name=name, shape=(1, 128), dtype=np.int32)
                 for name in ('input_ids', 'attention_mask')]
    graph = ct.convert(traced, convert_to='mlprogram', compute_precision=ct.precision.FLOAT16,
                       inputs=ct_inputs, outputs=[ct.TensorType(name='embeddings')],
                       minimum_deployment_target=ct.target.iOS17, skip_model_load=True)
    del traced, bert
    gc.collect()
    config = ct.optimize.coreml.OptimizationConfig(global_config=ct.optimize.coreml.OpLinearQuantizerConfig(
        mode='linear_symmetric', dtype='int8', granularity='per_tensor', weight_threshold=1024))
    model = ct.optimize.coreml.linear_quantize_weights(graph, config=config)
    model.short_description = 'Local multilingual Page Memory embeddings'
    model.author = 'Sentence Transformers; Core ML conversion for Boaz'
    model.license = 'Apache-2.0 (upstream); see upstream model card'
    model.user_defined_metadata['upstream_revision'] = REVISION
    model.save(str(dest / 'PageMemoryMiniLM.mlpackage'))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True, help='New output directory')
    parser.add_argument('--source-cache', type=Path, help='Use these downloaded inputs instead of reaching Hugging Face')
    args = parser.parse_args()
    args.output.mkdir()
    with tempfile.TemporaryDirectory(prefix='boaz-minilm-') as directory:
        source = Path(directory)
        gather(source, args.source_cache)
        coreml(source, args.output)
        for name in ('tokenizer.json', 'tokenizer_config.json'):
            shutil.copyfile(source / name, args.output / name)
        shutil.copyfile(source / 'README.md', args.output / 'UPSTREAM_MODEL.md')
    size = sum(path.stat().st_size for path in args.output.rglob('*') if path.is_file())
    print(f'{size} bytes before Core ML compilation or transport compression')


if __name__ == '__main__':
    main()
