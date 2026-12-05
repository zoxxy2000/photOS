#! /bin/bash
CONF_DIR=/data/photoframe
MOUNTPOINT_DAV=/data/photoframe/images_webdav
FOLDER_IMAGES=/data/photoframe/images_local
WEBDAV_CONF=${CONF_DIR}/conf/webdav.conf

if [ -e ${CONF_DIR}/conf/webdav_cert.pem ]
then
  DAVFS_CONF=/etc/photoframe/davfs2_owncert.conf
else
  DAVFS_CONF=/etc/photoframe/davfs2.conf
fi

#File that lists all available photos. Will be overwritten on sync
PHOTO_FILE_LIST=${CONF_DIR}/conf/filelist.txt

NO_IMAGES="/usr/share/photoframe/noimages.png"

ERROR_DIR="/tmp/photoframe"
mkdir -p $ERROR_DIR

SLIDESHOW_DELAY=3
SHUFFLE=true
START_RANDOM=false
SHOW_FILENAME=false
SHOW_VIDEOS=false
SMARTFIT=30
CEC_DEVICE_ID=-1
DISPLAY_MODE=fit # fit: whole picture | fill: fill screen, crop edges | blur: whole picture on blurred background
SHOW_INFO=none # none | date | folder | both: small label in the bottom right corner
INFO_FONT=/usr/share/fonts/dejavu/DejaVuSans.ttf

GPIO_PIN_NEXT=-1 # show next file
GPIO_PIN_PREVIOUS=-1 # show previous file
GPIO_PIN_PLAY=-1 # start/pause rotating images automatically
GPIO_ACTION_VALUE=0 # value to identify action, for an pullup the value should be 0, for pulldown 1

if [ -e ${CONF_DIR}/conf/photoframe.conf ]
then
  source ${CONF_DIR}/conf/photoframe.conf
fi

PARAMS_FBV="--noclear --smartfit ${SMARTFIT} --delay 1"

# The WebUI writes SLIDESHOW_DELAY as free text ("10", "10s", "10 sec").
# Keep only the digits; if nothing sensible is left, fall back to 3 seconds.
SLIDESHOW_DELAY=${SLIDESHOW_DELAY//[^0-9]/}
if [[ "${SLIDESHOW_DELAY}" =~ ^[0-9]{1,6}$ ]] && [ $((10#${SLIDESHOW_DELAY})) -ge 1 ]
then
  SLIDESHOW_DELAY=$((10#${SLIDESHOW_DELAY}))
else
  SLIDESHOW_DELAY=3
fi

case "$DISPLAY_MODE" in fit|fill|blur) ;; *) DISPLAY_MODE=fit ;; esac
# Videos need omxplayer, which newer systems no longer have
command -v omxplayer > /dev/null || SHOW_VIDEOS=false
case "$SHOW_INFO" in none|date|folder|both) ;; *) SHOW_INFO=none ;; esac

# Shuffle state: every file is shown exactly once per round, in random order.
# SHOWN_LIST lives on the data partition so a reboot continues the round.
SHOWN_LIST=${CONF_DIR}/conf/shown.list
DECK=${ERROR_DIR}/deck.list
SHOWN_HISTORY_BACK=0 # >0 while the PREVIOUS button walks back in history

# Image prepared in the background while the current one is shown
PREPARED_IMAGE=${ERROR_DIR}/prepared.image
CURRENT_IMAGE=${ERROR_DIR}/current.image



# configure control buttons
function init_gpio_input_pin() {
  if [ "${1}" != "-1" ]
    then
    if [ ! -d /sys/class/gpio/gpio${1} ]
    then
      echo ${1} > /sys/class/gpio/export
      echo "in" > /sys/class/gpio/gpio${1}/direction
    fi
  else 
    echo not configuring gpio
  fi
}

# Since Linux 6.6 the sysfs GPIO numbers of the Pi start at 512 or so instead
# of 0. Translate the configured BCM pin numbers to sysfs numbers.
GPIO_BASE=0
for chip in /sys/class/gpio/gpiochip*
do
  if [ -r "$chip/label" ] && grep -q "pinctrl-bcm2835" "$chip/label"
  then
    GPIO_BASE=$(cat "$chip/base")
  fi
done
[ "${GPIO_PIN_NEXT}" != "-1" ] && GPIO_PIN_NEXT=$(( GPIO_PIN_NEXT + GPIO_BASE ))
[ "${GPIO_PIN_PLAY}" != "-1" ] && GPIO_PIN_PLAY=$(( GPIO_PIN_PLAY + GPIO_BASE ))
[ "${GPIO_PIN_PREVIOUS}" != "-1" ] && GPIO_PIN_PREVIOUS=$(( GPIO_PIN_PREVIOUS + GPIO_BASE ))

init_gpio_input_pin ${GPIO_PIN_NEXT} 
init_gpio_input_pin ${GPIO_PIN_PLAY}
init_gpio_input_pin ${GPIO_PIN_PREVIOUS}

function read_conf {
  read -r firstline< $WEBDAV_CONF
  array=($firstline)
  echo ${array[0]}
}

# Rebuild the list of local files. Written to a temporary file first, so the
# slideshow never reads a half written list.
function update_filelist {
  if [ "$SHOW_VIDEOS" = true ]
  then
    find $FOLDER_IMAGES -type f \( -iname '*\.jpg' -o -iname '*\.jpeg' -o -iname '*\.png' -o -iname '*\.mp4' -o -iname '*\.mov' \) | sort > ${PHOTO_FILE_LIST}.new
  else
    find $FOLDER_IMAGES -type f \( -iname '*\.jpg' -o -iname '*\.jpeg' -o -iname '*\.png' \) | sort > ${PHOTO_FILE_LIST}.new
  fi
  if cmp -s ${PHOTO_FILE_LIST}.new $PHOTO_FILE_LIST
  then
    rm -f ${PHOTO_FILE_LIST}.new
  else
    mv ${PHOTO_FILE_LIST}.new $PHOTO_FILE_LIST
  fi
}

function sync {
error_settopic 10_Sync

if [ ! -f "$WEBDAV_CONF" ]; then
  error_write "No WebDAV server configured. Go to http://$(hostname)"
  return
fi

# Only one sync at a time (cron starts one every 30 minutes, a slow first
# sync can take longer). A lock older than 6 hours is left over and removed.
local lock=${ERROR_DIR}/sync.lock
if [ -d "$lock" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +360)" ]
then
  rmdir "$lock"
fi
if ! mkdir "$lock" 2> /dev/null
then
  echo "sync already running"
  return
fi

chmod 0600 ${WEBDAV_CONF}

mkdir -p $FOLDER_IMAGES
mkdir -p $MOUNTPOINT_DAV

REMOTE_DAV=$(read_conf)

ERROR=$(mount.davfs -o ro,conf=$DAVFS_CONF "$REMOTE_DAV" $MOUNTPOINT_DAV 2>&1 > /dev/null)
if [ $? -ne 0 ]
then
  error_write "Mounting $REMOTE_DAV failed: $ERROR"
fi

# Check if dav is mounted before starting rsync
if mount | grep -q " $MOUNTPOINT_DAV "
then
  local includes=(--include '*.png' --include '*.PNG' --include '*.jpg' --include '*.JPG' --include '*.jpeg' --include '*.JPEG')
  if [ "$SHOW_VIDEOS" = true ]
  then
    includes+=(--include '*.mp4' --include '*.MP4' --include '*.mov' --include '*.MOV')
  fi

  # Never let a server that answers with an empty folder (offline, wrong
  # login, maintenance) wipe the local pictures: only delete when it lists files.
  local delete=(--delete)
  local remote_count local_count
  remote_count=$(find $MOUNTPOINT_DAV -type f 2> /dev/null | head -n 1 | wc -l)
  local_count=$(find $FOLDER_IMAGES -type f | head -n 1 | wc -l)
  if [ "$remote_count" -eq 0 ] && [ "$local_count" -gt 0 ]
  then
    delete=()
    error_write "Server shows no pictures, keeping the local ones"
  fi

  # rsync in the background, so new pictures already show up while a long
  # (first) sync is still running
  rsync -vtrm "${includes[@]}" --include '*/' --exclude '*' "${delete[@]}" $MOUNTPOINT_DAV/ $FOLDER_IMAGES > /dev/null 2> ${ERROR_DIR}/rsync.err &
  local rsync_pid=$!
  local waited=0
  while kill -0 $rsync_pid 2> /dev/null
  do
    sleep 5
    waited=$((waited + 5))
    # every minute, let the slideshow see what has arrived so far
    [ $((waited % 60)) -eq 0 ] && update_filelist
  done
  wait $rsync_pid || error_write "Syncing images failed: $(tail -n 3 ${ERROR_DIR}/rsync.err)"

  umount $MOUNTPOINT_DAV
fi

update_filelist
rmdir "$lock"
}


ERROR_TOPIC="";

function error_display {
  TTY=/dev/tty0
  echo -en "\e[H" > $TTY # Move tty cursor to beginning (1,1)
  for f in $ERROR_DIR/*.txt; do
    [[ -f $f ]] || continue
    cat $f > $TTY
  done
}

function error_settopic {
  ERROR_TOPIC=$1.txt;
  > $ERROR_DIR/$ERROR_TOPIC
}

function error_write {
  echo $1 >> $ERROR_DIR/$ERROR_TOPIC
}

num_files=0;
file_num=0;

if [ "$START_RANDOM" = true ]
then
  file_num=$RANDOM
fi


# Milliseconds since epoch without forking a process (bash 5 EPOCHREALTIME)
function update_now_ms {
  if [ -n "${EPOCHREALTIME}" ]
  then
    local t=${EPOCHREALTIME/[.,]/}
    NOW_MS=$(( 10#${t} / 1000 ))
  else
    NOW_MS=$(( $(date +%s) * 1000 ))
  fi
}

# Print the lines of stdin in random order (busybox has no shuf)
function shuffle_lines {
  awk -v seed="${RANDOM}${RANDOM}" 'BEGIN { srand(seed) } { printf "%d\t%s\n", int(rand() * 1000000000), $0 }' \
    | sort -n -k1,1 | cut -f2-
}

# Build a new shuffled deck with all files not yet shown in this round.
# When every file was shown, a new round starts.
function build_deck {
  touch "$SHOWN_LIST"

  awk 'FILENAME == ARGV[1] { shown[$0] = 1; next } !($0 in shown)' "$SHOWN_LIST" "$PHOTO_FILE_LIST" | shuffle_lines > "$DECK"

  if [ ! -s "$DECK" ]
  then
    # Round complete: start a new one, but never repeat the last image directly
    local last
    last=$(tail -n 1 "$SHOWN_LIST")
    > "$SHOWN_LIST"
    shuffle_lines < "$PHOTO_FILE_LIST" > "$DECK"
    if [ -n "$last" ] && [ "$(head -n 1 "$DECK")" = "$last" ] && [ "$(wc -l < "$DECK")" -gt 1 ]
    then
      { tail -n +2 "$DECK"; echo "$last"; } > "${DECK}.tmp" && mv "${DECK}.tmp" "$DECK"
    fi
  fi
}

# Remember that an image was really put on screen (not while browsing history)
function mark_shown {
  [ "$SHUFFLE" = true ] || return
  [ $SHOWN_HISTORY_BACK -eq 0 ] || return
  [ "$1" != "$NO_IMAGES" ] || return
  touch "$SHOWN_LIST"
  [ "$(tail -n 1 "$SHOWN_LIST")" = "$1" ] && return
  echo "$1" >> "$SHOWN_LIST"
}

function get_shuffled_image {
  IMAGE=""

  # The PREVIOUS button walked back in history: walk forward again first
  if [ $SHOWN_HISTORY_BACK -gt 0 ]
  then
    SHOWN_HISTORY_BACK=$((SHOWN_HISTORY_BACK - 1))
    IMAGE=$(tail -n $((SHOWN_HISTORY_BACK + 1)) "$SHOWN_LIST" | head -n 1)
    [ -f "$IMAGE" ] && return
    SHOWN_HISTORY_BACK=0
    IMAGE=""
  fi

  local tries=0
  while [ -z "$IMAGE" ] && [ $tries -lt 3 ]
  do
    # Rebuild the deck when it is used up or the sync produced a new file list
    if [ ! -s "$DECK" ] || [ "$PHOTO_FILE_LIST" -nt "$DECK" ]
    then
      build_deck
      tries=$((tries + 1))
    fi

    while [ -s "$DECK" ]
    do
      IMAGE=$(head -n 1 "$DECK")
      sed -i 1d "$DECK"
      [ -f "$IMAGE" ] && return
      IMAGE=""
    done
  done
}

function get_image {
  local rnd_num
  rnd_num=-1

  IMAGE=""
  num_files=0
  if [ -f $PHOTO_FILE_LIST ]
  then
    num_files=$(wc -l < "$PHOTO_FILE_LIST")
  fi

  if [ $num_files -gt 0 ]
  then
    if [ "$SHUFFLE" = true ]
    then
      get_shuffled_image
    else
      # sed counts from 1 to N (not 0 to N-1)
      file_num=$((file_num % $num_files));
      file_num=$((file_num+1));
      rnd_num=$file_num
      IMAGE=$(sed "${rnd_num}q;d" $PHOTO_FILE_LIST)
    fi
  fi

  if [ -z "$IMAGE" ]
  then
    IMAGE=$NO_IMAGES
  fi
}

function get_previous_image() {
  if [ "$SHUFFLE" = true ]
  then
    local count
    touch "$SHOWN_LIST"
    count=$(wc -l < "$SHOWN_LIST")
    if [ $((SHOWN_HISTORY_BACK + 2)) -le $count ]
    then
      SHOWN_HISTORY_BACK=$((SHOWN_HISTORY_BACK + 1))
    fi
    IMAGE=$(tail -n $((SHOWN_HISTORY_BACK + 1)) "$SHOWN_LIST" | head -n 1)
    [ -f "$IMAGE" ] || IMAGE=$NO_IMAGES
    return
  fi

  file_num=$((file_num + $num_files));
  file_num=$((file_num-2));

  get_image
}

function is_gpio_pressed() {
  if [ ! -d /sys/class/gpio/gpio${1} ]
  then
    false
    return
  fi

  if [ "$(cat /sys/class/gpio/gpio${1}/value)" -eq "${GPIO_ACTION_VALUE}" ]
  then
    true
    return
  else
    false
    return
  fi
}

function is_image {
  file "$1" | cut -d':' -f2 | grep -qE 'image|bitmap'
}

# Text for the label in the corner: recording date and/or folder
function info_text {
  local src="$1"
  local date="" folder="" text=""

  if [ "$SHOW_INFO" = date ] || [ "$SHOW_INFO" = both ]
  then
    date=$($IDENTIFY -ping -format '%[EXIF:DateTimeOriginal]' "$src" 2> /dev/null)
    # "2023:07:14 15:22:01" -> "14.07.2023"
    if [[ "$date" =~ ^([0-9]{4}):([0-9]{2}):([0-9]{2}) ]]
    then
      date="${BASH_REMATCH[3]}.${BASH_REMATCH[2]}.${BASH_REMATCH[1]}"
    else
      date=""
    fi
  fi

  if [ "$SHOW_INFO" = folder ] || [ "$SHOW_INFO" = both ]
  then
    folder=$(dirname "${src#${FOLDER_IMAGES}/}")
    [ "$folder" = "." ] && folder=""
  fi

  text="$folder"
  [ -n "$date" ] && text="${text:+$text  ·  }$date"
  # ImageMagick treats % in -annotate text as an escape
  echo "${text//%/%%}"
}

# Copy, rotate and scale an image to screen size, so fbv only has to show a
# small file. Runs in the background while the previous image is on screen.
function prepare_image {
  local src="$1"
  local dst="$2"
  local size
  size=$(tr ',' 'x' 2>/dev/null < /sys/class/graphics/fb0/virtual_size)

  if [ -n "$size" ] && [ -n "$MAGICK" ] && [ "$src" != "$NO_IMAGES" ]
  then
    local text=""
    [ "$SHOW_INFO" != none ] && [ -f "$INFO_FONT" ] && text=$(info_text "$src")

    # jpeg:size must come before the input file: then libjpeg decodes at a
    # reduced size, which is much faster and needs far less memory. The limits
    # keep ImageMagick from being killed for lack of memory on a Pi Zero.
    local args=(-limit memory 64MiB -limit map 128MiB -define jpeg:size=${size} "$src" -auto-orient)

    case "$DISPLAY_MODE" in
      fill)
        args+=(-resize "${size}^" -gravity center -extent "${size}")
        ;;
      blur)
        # Background: the picture itself, filling the screen, blurred cheaply
        # by scaling it down and up again, and darkened a little
        args+=(\( -clone 0 -resize "${size}^" -gravity center -extent "${size}" -scale 5% -blur 0x2 -resize "${size}!" -brightness-contrast -25x0 \)
               \( -clone 0 -resize "${size}" \) -delete 0 -gravity center -composite)
        ;;
      *)
        if [ -n "$text" ]
        then
          # Letterbox to the full screen, so fbv does not crop the label away
          args+=(-resize "${size}" -background black -gravity center -extent "${size}")
        else
          args+=(-resize "${size}>")
        fi
        ;;
    esac

    if [ -n "$text" ]
    then
      local h=${size#*x}
      local pt=$(( h / 36 ))
      [ $pt -lt 12 ] && pt=12
      args+=(-gravity SouthEast -font "$INFO_FONT" -pointsize $pt -fill white -undercolor '#00000099'
             -annotate +$(( pt ))+$(( pt )) " $text ")
    fi

    if nice -n 10 $MAGICK "${args[@]}" -quality 92 "jpg:${dst}.tmp" &> /dev/null
    then
      mv "${dst}.tmp" "$dst"
      return
    fi
  fi

  cp "$src" "$dst"
  jhead -autorot "$dst" &> /dev/null
}

function start {
  local IMAGE=$NO_IMAGES
  local AUTO_NEXT_MODE=true # show next file after SLIDESHOW_DELAY
  local IS_IMAGE=false
  local PID=-1 # pid of omxplayer do detect video end
  local SHOWN_SINCE_MS=0
  local NEXT_IMAGE="" # file prepared in the background
  local PREPARE_PID=-1

  MAGICK=""
  IDENTIFY=""
  if command -v magick > /dev/null
  then
    MAGICK=magick
    IDENTIFY="magick identify"
  elif command -v convert > /dev/null
  then
    MAGICK=convert
    IDENTIFY=identify
  fi

  counter=0
  error_settopic 01_Startup
  error_write "Go to http://$(hostname) to configure photOS"

  UPDATE_MEDIA=false
  while true; do
    if is_gpio_pressed ${GPIO_PIN_NEXT}
    then
      if [ -n "$NEXT_IMAGE" ]
      then
        IMAGE=$NEXT_IMAGE # already chosen and probably prepared
      else
        get_image
      fi
      UPDATE_MEDIA=true
      usleep 500000
    elif is_gpio_pressed ${GPIO_PIN_PREVIOUS}
    then
      get_previous_image
      NEXT_IMAGE=""
      UPDATE_MEDIA=true
      usleep 500000
    elif is_gpio_pressed ${GPIO_PIN_PLAY}
    then
      usleep 500000
      if ${AUTO_NEXT_MODE}
      then
        AUTO_NEXT_MODE=false
      else
        AUTO_NEXT_MODE=true
      fi
      continue
    fi

    if ${AUTO_NEXT_MODE} && ! ${UPDATE_MEDIA}
    then
      if [ "$IS_IMAGE" = true ]
      then
        # image was shown for slide show delay
        update_now_ms
        if [ $(( NOW_MS - SHOWN_SINCE_MS )) -ge $(( SLIDESHOW_DELAY * 1000 )) ]
        then
          UPDATE_MEDIA=true
          if [ -n "$NEXT_IMAGE" ]
          then
            IMAGE=$NEXT_IMAGE
          else
            get_image
          fi
        fi
      else
        # Check if video has ended
        if ! [ -d "/proc/$PID" ]; then
          # Video has ended, new media can be shown
          UPDATE_MEDIA=true
          get_image
        fi
      fi
    fi

    if ${UPDATE_MEDIA}
    then
      UPDATE_MEDIA=false
      echo $IMAGE

      IS_IMAGE=false
      if is_image "$IMAGE"
      then
        IS_IMAGE=true
      fi

      if ${IS_IMAGE}
      then
        # Let a running background preparation finish first
        [ $PREPARE_PID -gt 0 ] && wait $PREPARE_PID 2> /dev/null
        if [ -z "$NEXT_IMAGE" ] || [ "$NEXT_IMAGE" != "$IMAGE" ] || [ $PREPARE_PID -le 0 ]
        then
          prepare_image "$IMAGE" "$PREPARED_IMAGE"
        fi
        PREPARE_PID=-1
        mv -f "$PREPARED_IMAGE" "$CURRENT_IMAGE"

        fbv $PARAMS_FBV "$CURRENT_IMAGE"
        # Start the timer when the image is actually on screen
        update_now_ms
        SHOWN_SINCE_MS=$NOW_MS
      else
        omxplayer --no-keys "$IMAGE" &
        PID=$!
      fi
      mark_shown "$IMAGE"
      NEXT_IMAGE=""

      if [ "$SHOW_FILENAME" = true ]
      then
        # abuse error reporting to show the path of the current picture
        error_settopic 02_Current
        #don't show the FOLDER_IMAGES prefix
        error_write "$( echo "$IMAGE" | sed -e "s|^${FOLDER_IMAGES}/||" )"
      fi

      error_display

      counter=$((counter+1))
      if [ $counter -eq 10 ]
      then
        error_settopic 01_Startup
      fi

      # Prepare the next image while this one is on screen
      if ${IS_IMAGE} && ${AUTO_NEXT_MODE}
      then
        local SHOWING=$IMAGE
        get_image
        if is_image "$IMAGE"
        then
          NEXT_IMAGE=$IMAGE
          prepare_image "$NEXT_IMAGE" "$PREPARED_IMAGE" &
          PREPARE_PID=$!
        else
          # Videos are not prepared; show it when the time is up
          NEXT_IMAGE=$IMAGE
          PREPARE_PID=-1
        fi
        IMAGE=$SHOWING
      fi
    fi

    usleep 200000 # busybox sleep has no fractions
  done
}


function display {
  case "$1" in
    on)
        vcgencmd display_power 1
        if [ "${CEC_DEVICE_ID}" != "-1" ]
        then
          echo "on ${CEC_DEVICE_ID}" | cec-client -s -d 1
        fi
        ;;

    off)
        vcgencmd display_power 0
        if [ "${CEC_DEVICE_ID}" != "-1" ]
        then
          echo "standby ${CEC_DEVICE_ID}" | cec-client -s -d 1
        fi
        ;;

    *)
        echo "Usage: $0 display {on|off}"
        exit 1
esac
}


case "$1" in
    start)
        start
        ;;

    stop)
        stop
        ;;

    restart)
        stop
        start
        ;;

    sync)
        sync
        ;;

    display)
        display $2
        ;;

    test)
        get_image
        ;;

    *)
        echo "Usage: $0 {start|stop|restart|sync|display on/off}"
        exit 1
esac
