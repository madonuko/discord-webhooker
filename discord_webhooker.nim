import std/[httpclient, json, strutils, nativesockets, sugar, sequtils, strformat]
import mummy, mummy/routers
#import dotenv

#dotenv.load()

# https://docs.discord.com/developers/resources/webhook#execute-webhook
# docs on webhook json


const
  DISCORD_WEBHOOK_URL {.strdefine.} = ""
  PORT {.intdefine.}: uint16 = 50007

if DISCORD_WEBHOOK_URL == "":
  echo "Please set -d:DISCORD_WEBHOOK_URL during `nim c`."
  quit 1


proc send_request(c: HttpClient, json: JsonNode) {.gcsafe.} =
  var r = c.post(DISCORD_WEBHOOK_URL, $json)
  if parseInt(r.status) >= 400:
    echo fmt"ERROR: obtained status {r.status}, json: {json}"
    echo fmt"ERROR: resp body: {r.body}"

proc github_terra_pr(request: Request) {.gcsafe.} =
  var headers: httpheaders.HttpHeaders
  headers["Content-Type"] = "text/plain"
  let payload = request.body.parseJson
  echo request.headers["X-Github-Event"]
  echo payload
  if request.headers["X-Github-Event"] != "pull_request" or payload["action"].getStr != "opened":
    echo "ignoring above request"
    request.respond(204, headers, "")
    return
  let pr = payload["pull_request"]
  if pr["user"]["type"].getStr == "Bot" or pr["user"]["login"].getStr == "raboneko":
    request.respond(204, headers, "")
    return
  var body = pr{"body"}.getStr("").strip
  if body.len > 1800:
    body = body[0 .. 1800] & "…*[description truncated]*"
  # fetch changed files from the API
  var files = ""
  let c = newHttpClient(userAgent = "discord-webhooker")
  try:
    let filesJson = c.getContent(pr["url"].getStr & "/files").parseJson
    let names = filesJson.elems.map(f => f["filename"].getStr)
    if names.len > 5:
      files = "-# " & $names.len & " files changed"
    else:
      files = "-# " & names.join(", ")
  except CatchableError as e:
    files = "-# (files: " & e.msg & ")"
  let json = %*
    { "content": "## :new: PR $6[#$1](<$2>): $3\n-# by $4\n>>> $5\n$7" % [$pr["number"].getInt, pr["html_url"].getStr, pr["title"].getStr, pr["user"]["login"].getStr, body, payload["repository"]["full_name"].getStr, files], "flags": 4 }
  let c2 = newHttpClient()
  c2.headers = newHttpHeaders({ "Content-Type": "application/json" })
  echo c2.post(DISCORD_WEBHOOK_URL, $json).body
  request.respond(204, headers, "")
  return


proc github_terra(request: Request) {.gcsafe.} =
  var headers: httpheaders.HttpHeaders
  headers["Content-Type"] = "text/plain"
  let payload = request.body.parseJson
  echo request.headers["X-Github-Event"]
  echo payload
  if payload.hasKey("comment") and (
      payload["comment"]["user"]["type"].getStr == "Bot" or
      payload["comment"]["user"]["login"].getStr == "raboneko"
    ) or payload.hasKey("issue") and (
      payload["issue"]["user"]["type"].getStr == "Bot" or
      payload["issue"]["user"]["login"].getStr == "raboneko"
    ):
    request.respond(204, headers, "")
    return
  let c = newHttpClient()
  c.headers = newHttpHeaders({ "Content-Type": "application/json" })
  if request.headers["X-Github-Event"] == "issue_comment":
    var body = payload["comment"]["body"].getStr.strip.splitLines.map(s => "> " & s).join("\n")
    if body.len > 1000:
      body = body[0 .. 1000] & "…*[comment body truncated]*"
    let json = %*
      { "content": "$1\n-# $2 | $6[#$3](<$4>): $5" % [body, payload["comment"]["user"]["login"].getStr, $payload["issue"]["number"].getInt, payload["comment"]["html_url"].getStr, payload["issue"]["title"].getStr, payload["repository"]["full_name"].getStr], "flags": 4 }
    echo c.post(DISCORD_WEBHOOK_URL, $json).body
    request.respond(204, headers, "")
    return
  if request.headers["X-Github-Event"] == "issues" and payload["action"].getStr == "opened":
    let prefix = "## :new: $6[#$1](<$2>): $3\n-# by $4\n>>> " % [
      $payload["issue"]["number"].getInt,
      payload["issue"]["html_url"].getStr,
      payload["issue"]["title"].getStr,
      payload["issue"]["user"]["login"].getStr,
      payload["repository"]["full_name"].getStr
    ]
    const suffix = "…*[body truncated]*"
    const LIMIT = 2000

    var body = payload["issue"]["body"].getStr.strip
    let budget = LIMIT - prefix.len - suffix.len
    if body.len > budget:
      body = body[0 ..< budget] & suffix

    let json = %*{ "content": prefix & body, "flags": 4 }
    echo c.post(DISCORD_WEBHOOK_URL, $json).body
    request.respond(204, headers, "")
    return
  
  github_terra_pr(request)

  echo "ignoring above request"
  request.respond(204, headers, "")
  return

var router: Router
router.post("/github-terra", github_terra)

let server = newServer(router)
echo "serving on port: " & $PORT
server.serve(nativesockets.Port(PORT))
