# Shared by run.sh and murphy-fast.sh. Both set lab and work before sourcing.
prepare_maia() {
    local input="$HOME/Library/Caches/Blunderstudy-release"
    mkdir "$work/Maia" "$work/source"
    while read -r hash name url; do
        if [[ "$1" == "source" && "$name" != "source.tar.gz" ]]; then continue; fi
        if [[ -f "$input/$name" ]]; then
            cp "$input/$name" "$work/Maia/$name"
        else
            curl -q -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$work/Maia/$name"
        fi
        (cd "$work/Maia" && echo "$hash  $name" | shasum -a 256 -c -)
    done < "$lab/../../maia/downloads.txt"
    tar -xzf "$work/Maia/source.tar.gz" -C "$work/source" --strip-components 1
}

prepare_environment() {
    local env="$work/$1"
    shift
    uv --no-config venv --python 3.12.16 "$env"
    "$env/bin/python" --version
    grep '^setuptools==' "$lab/requirements.txt" |
        uv --no-config pip install --python "$env" --require-hashes --only-binary :all: -r -
    uv --no-config pip install --python "$env" --require-hashes --no-build-isolation "$@"
    uv --no-config pip check --python "$env"
    uv --no-config pip freeze --python "$env"
}

prepare_conversion() {
    grep -v '^numpy==' "$lab/requirements.txt" > "$work/shared.txt"
    prepare_environment conversion -r "$work/shared.txt" -r "$lab/conversion.txt"
}

export PYTHONPATH="$work/source" PYTHONDONTWRITEBYTECODE=1 HF_HUB_OFFLINE=1
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1
