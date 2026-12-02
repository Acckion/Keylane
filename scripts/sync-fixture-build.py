"""Prepare a fixture from one fresh Swift Build output, never from a guessed test layout."""
import pathlib
import shlex
import shutil
import sys


def prepare(build, binary, destination, architecture):
    build = pathlib.Path(build).resolve(strict=True)
    binary = pathlib.Path(binary).resolve(strict=True)
    destination = pathlib.Path(destination)

    def owned(path):
        resolved = path.resolve(strict=True)
        if not resolved.is_relative_to(build):
            raise ValueError(f'Fixture input is outside its fresh build: {path.name}')
        return resolved

    owned(binary / 'Keylane')
    candidates = [p for p in build.rglob('Keylane.LinkFileList')
                  if p.parent.name == architecture and p.parent.parent.name == 'Objects-normal']
    if len(candidates) != 1:
        raise ValueError(f'Expected one fresh Keylane link file list for {architecture}, found {len(candidates)}')
    link_list = owned(candidates[0])
    objects = [owned(pathlib.Path(p)) for p in shlex.split(link_list.read_text())]
    if not objects or any(p.suffix != '.o' or not p.is_file() for p in objects):
        raise ValueError('Fresh Keylane link list must contain existing object files')
    modules = [owned(link_list.parent / 'Keylane.swiftmodule')]
    modules += [owned(binary / name) for name in ('KeylaneCore.swiftmodule', 'KeylaneProviderConfig.swiftmodule', 'Yams.swiftmodule')]
    cyaml = owned(build / 'checkouts/Yams/Sources/CYaml/include')
    if not cyaml.is_dir():
        raise ValueError('CYaml headers missing from fresh dependency checkout')
    # Validate the complete input set before copying. Duplicate object basenames in
    # different targets must not silently overwrite each other.
    destination.mkdir(parents=True, exist_ok=False)
    copied = []
    for index, source in enumerate(objects):
        target = destination / f'object-{index}.o'
        shutil.copy2(source, target)
        copied.append(target.resolve())
    for source in modules:
        target = destination / source.name
        if source.is_dir():
            shutil.copytree(source, target)
        else:
            shutil.copy2(source, target)
    response = destination.parent / 'objects.rsp'
    response.write_text('\n'.join('"' + str(p).replace('\\', '\\\\').replace('"', '\\"') + '"' for p in copied) + '\n')
    return cyaml


if __name__ == '__main__':
    try:
        print(prepare(*sys.argv[1:]))
    except (OSError, ValueError) as failure:
        raise SystemExit(f'Cannot prepare current-build sync fixture: {failure}')
