import tornado.web

import subprocess
import re

filename="/data/etc/crontabs/root"
photos_conf="/data/photoframe/conf/photoframe.conf"

# Choices offered in the web UI: (value in photoframe.conf, label)
DISPLAY_MODES=[
  ("fit", "Whole picture (black borders)"),
  ("fill", "Fill screen (edges are cropped)"),
  ("blur", "Whole picture on blurred background"),
]
INFO_MODES=[
  ("none", "Nothing"),
  ("date", "Recording date"),
  ("folder", "Folder name"),
  ("both", "Folder name and recording date"),
]


class DisplayHandler(tornado.web.RequestHandler):
    def get(self):
        fromhour=""
        fromminute=""
        tohour=""
        tominute=""
        cronjobs=readData()

        for cronjob in cronjobs:
          if (cronjob["state"]=="on"):
            fromhour=cronjob["hour"]
            fromminute=cronjob["minute"]
          elif (cronjob["state"]=="off"):
            tohour=cronjob["hour"]
            tominute=cronjob["minute"]

        self.render("display.html", title="Display", isOn=isOn(),
                    fromhour=fromhour, fromminute=fromminute, tohour=tohour, tominute=tominute,
                    slideshowdelay=getDelay(),
                    displaymode=getOption("DISPLAY_MODE", "fit"), displaymodes=DISPLAY_MODES,
                    showinfo=getOption("SHOW_INFO", "none"), infomodes=INFO_MODES)

    def post(self):
        self.set_header("Content-Type", "text/plain")
        action=self.get_body_argument("action")
        if (action=="off"):
          setOn(False)
        elif (action=="on"):
          setOn(True)
        elif (action=="set"):
          fromhour=self.get_body_argument("fromhour").strip()
          fromminute=self.get_body_argument("fromminute").strip()
          tohour=self.get_body_argument("tohour").strip()
          tominute=self.get_body_argument("tominute").strip()

          if (fromhour=="" and fromminute=="" and tohour=="" and tominute==""):
            # All fields empty: switch the timer off
            writeData([])
          elif (isHour(fromhour) and isMinute(fromminute) and isHour(tohour) and isMinute(tominute)):
            cronjobon={"minute": fromminute, "hour": fromhour, "day": "*", "month": "*", "dayofweek": "*", "state": "on"}
            cronjoboff={"minute": tominute, "hour": tohour, "day": "*", "month": "*", "dayofweek": "*", "state": "off"}
            writeData([cronjobon, cronjoboff])

        elif (action=="setdelay"):
          delay=self.get_body_argument("slideshowdelay").strip()
          if re.match(r'^[0-9]{1,6}$', delay) and int(delay) > 0:
            setDelay(int(delay))
            restartSlideshow()

        elif (action=="setlook"):
          displaymode=self.get_body_argument("displaymode")
          showinfo=self.get_body_argument("showinfo")
          if displaymode in [m[0] for m in DISPLAY_MODES]:
            setOption("DISPLAY_MODE", displaymode)
          if showinfo in [m[0] for m in INFO_MODES]:
            setOption("SHOW_INFO", showinfo)
          restartSlideshow()

        self.redirect("/display")


def isHour(value):
  return re.match(r'^[0-9]{1,2}$', value) is not None and int(value) <= 23

def isMinute(value):
  return re.match(r'^[0-9]{1,2}$', value) is not None and int(value) <= 59


def isOn():
    result=subprocess.check_output(["vcgencmd", "display_power"], encoding="utf-8")
    match=re.search('display_power=(.)', result)
    return (match.group(1)== "1")

def setOn(state):
    if (state):
      subprocess.check_output(["photoframe.sh", "display", "on"])
    else:
      subprocess.check_output(["photoframe.sh", "display", "off"])

def restartSlideshow():
  # photoframe.sh reads its settings only when it starts
  try:
    subprocess.Popen(["/etc/init.d/S80photoframe", "restart"])
  except OSError:
    pass


def getOption(key, default=""):
  value=default
  searchstring='^{key}=(.*)$'.format(key=re.escape(key))

  try:
    f = open(photos_conf, "r")
  except:
    pass
  else:
    for line in f:
      match=re.search(searchstring, line.strip())
      if match:
        value=match.group(1).strip('"')
    f.close()

  return value


def setOption(key, value):
  lines=[]
  added=False
  searchstring='^{key}=(.*)$'.format(key=re.escape(key))
  newline="{key}={value}\n".format(key=key, value=value)

  try:
    f = open(photos_conf, "r")
  except:
    pass
  else:
    for line in f:
      if re.search(searchstring, line.strip()):
        if not added:
          lines.append(newline)
          added=True
      else:
        lines.append(line)
    f.close()

  if not added:
    if lines and not lines[-1].endswith("\n"):
      lines[-1]+="\n"
    lines.append(newline)

  with open(photos_conf, 'w') as file:
    file.writelines(lines)


def getDelay():
  return getOption("SLIDESHOW_DELAY")

def setDelay(delay):
  setOption("SLIDESHOW_DELAY", delay)



re_searchstring=r' *([^ ]+) +([^ ]+) +([^ ]+) +([^ ]+) +([^ ]+) +/usr/bin/photoframe\.sh display (on|off)'


def readData():
  data=[]

  try:
    f = open(filename, "r")
  except:
    pass
  else:
    for line in f:
      match=re.search(re_searchstring, line)
      if match:
        cronjob={}
        cronjob["minute"]   =match.group(1)
        cronjob["hour"]     =match.group(2)
        cronjob["day"]      =match.group(3)
        cronjob["month"]    =match.group(4)
        cronjob["dayofweek"]=match.group(5)
        cronjob["state"]    =match.group(6)

        data.append(cronjob)

    f.close()

  return data



def filterRules(lines):
  newlines=[]
  for line in lines:
    if not (re.search(re_searchstring, line)):
      newlines.append(line)

  return newlines

def writeData(rules):
  content=[]
  try:
    f = open(filename, "r")
  except:
    pass
  else:
    content = f.readlines()
    content = filterRules(content)
    f.close()

  for rule in rules:
    stringrule="{minute} {hour} {day} {month} {dayofweek} /usr/bin/photoframe.sh display {state}\n".format(minute=rule["minute"], hour=rule["hour"], day=rule["day"], month=rule["month"], dayofweek=rule["dayofweek"], state=rule["state"])
    content.append(stringrule)

  f = open(filename, "w")
  f.writelines(content)
  f.close()

  try:
    subprocess.Popen(["/etc/init.d/S51crond","restart"])
  except OSError:
    pass
