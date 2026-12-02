# Qwen-Image 2.1 Turbo through sd-cli, on its own. Assumes the chat model is off.
#   generate "a lighthouse at dusk"
#   generate -r photo.jpg "add a rocket behind the person"
#   generate -r room.jpg -r sofa.jpg "put the sofa from Picture 2 in the room in Picture 1"
#   generate -s 1536x1024 -o ~/Desktop/rocket.png "a rocket at dawn"
generate() {
  local models=~/.localluna/models sd=~/.localluna/sd-bin/sd-cli
  local out=~/Desktop/generated-$(date +%Y%m%d-%H%M%S).png
  local width=1024 height=1536 sized= preview= opt OPTIND=1 prompt r
  local -a refs args
  local usage='usage: generate [-p] [-r photo]... [-s WIDTHxHEIGHT] [-o out.png] "prompt"

  (no -r)        draw a new image from the prompt
  -r photo       edit this photo; repeat for several ("Picture 1", "Picture 2")
  -s WxH         size, divisible by 32 (default 1024x1536; edits keep the photo'"'"'s shape)
  -o out.png     where to save (default ~/Desktop/generated-<time>.png)
  -p             write a rough preview after every step to ~/Desktop/preview.png
  -h             show this help

  generate "a lighthouse at dusk"
  generate -r photo.jpg "add a rocket behind the person"

Needs the chat model off: make stop-llm or code-llm-stop'
  while getopts "hpr:s:o:" opt; do
    case $opt in
      h) print -- "$usage"; return 0 ;;
      p) preview=1 ;;
      r) refs+=("$OPTARG") ;;
      s) width=${OPTARG%x*}; height=${OPTARG#*x}; sized=1 ;;
      o) out=$OPTARG ;;
      *) print -u2 -- "$usage"; return 1 ;;
    esac
  done
  shift $((OPTIND - 1))
  prompt="$*"
  if [[ -z $prompt ]]; then
    print -u2 -- "$usage"
    return 1
  fi
  for r in $refs; do
    [[ -f $r ]] || { print -u2 "generate: no such photo: $r"; return 1; }
  done
  # The 18 GiB budget below is only safe with the memory free
  if pgrep -x llama-server >/dev/null; then
    print -u2 "generate: llama-server is running, stop it first: make stop-llm (Luna) or code-llm-stop (Zed)"
    return 1
  fi
  if pgrep -x sd-server >/dev/null || pgrep -x sd-cli >/dev/null; then
    print -u2 "generate: another render is using the GPU (make stop-image-engine, or wait for sd-cli)"
    return 1
  fi

  # sd-cli only reads PNG and JPEG, and ignores a phone photo's rotation tag.
  # Quick Look turns anything macOS can open into an upright PNG.
  local tmp i=0 pic
  local -a upright
  if (( $#refs )); then
    tmp=$(mktemp -d /tmp/generate.XXXXXX)
    for r in $refs; do
      mkdir -p "$tmp/$((++i))"
      qlmanage -t -s 2048 -o "$tmp/$i" "$r" >/dev/null 2>&1
      pic=("$tmp/$i"/*.png(N))
      if [[ ! -f $pic ]]; then
        print -u2 "generate: couldn't read $r"
        rm -rf "$tmp"
        return 1
      fi
      upright+=("$pic")
    done
  fi

  # An edit is drawn at its first photo's shape, up to 1024x1536's pixels
  if (( $#upright )) && [[ -z $sized ]]; then
    read width height <<< "$(sips -g pixelWidth -g pixelHeight "$upright[1]" | awk -v max=1572864 '
      /pixelWidth/ { w = $2 } /pixelHeight/ { h = $2 }
      END { s = sqrt(max / (w * h)); if (s > 1) s = 1; print int(w * s / 32) * 32, int(h * s / 32) * 32 }')"
  fi

  # The photos share the picture's pixels, so memory doesn't grow with their size
  local w h
  for pic in $upright; do
    read w h <<< "$(sips -g pixelWidth -g pixelHeight "$pic" | awk -v max=$(( width * height / $#upright )) '
      /pixelWidth/ { w = $2 } /pixelHeight/ { h = $2 }
      END { s = sqrt(max / (w * h)); if (s > 1) s = 1; print int(w * s), int(h * s) }')"
    sips -z $h $w "$pic" >/dev/null
  done

  args=(
    --diffusion-model $models/unsloth__Qwen-Image-2.1-Turbo-GGUF/qwen-image-2.1-turbo-Q6_K_XL.gguf
    --vae $models/Comfy-Org__Qwen-Image-2.1/qwen_image_2.1_vae_bf16.safetensors
    --llm $models/unsloth__Qwen3-VL-8B-Instruct-GGUF/Qwen3-VL-8B-Instruct-UD-Q4_K_XL.gguf
    --sigmas qwen-image-2.1-turbo --steps 8 --cfg-scale 1.0 --sampling-method euler
    --offload-to-cpu --params-backend diffusion=disk,te=disk --mmap
    --max-vram 18 --backend vae=cpu --seed -1
    -W $width -H $height -p "$prompt" -o "$out"
  )
  if (( $#upright )); then
    args+=(--llm_vision $models/unsloth__Qwen3-VL-8B-Instruct-GGUF/mmproj-BF16.gguf)
    for pic in $upright; do args+=(-r "$pic"); done
  fi

  [[ -n $preview ]] && args+=(--preview proj --preview-interval 1 --preview-path ~/Desktop/preview.png)

  print "Rendering ${width}x${height} to $out"
  caffeinate -is "$sd" "${args[@]}"
  local rc=$?
  [[ -n $tmp ]] && rm -rf "$tmp"
  (( rc == 0 )) && open "$out"
  return $rc
}
