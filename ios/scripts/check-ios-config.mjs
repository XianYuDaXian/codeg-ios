import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..")
const ios = join(root, "ios")
const failures = []

function fail(message) {
  failures.push(message)
}

function read(path) {
  return readFileSync(path, "utf8")
}

function indentOf(line) {
  return line.match(/^ */)[0].length
}

function blockAt(lines, index) {
  const base = indentOf(lines[index])
  const body = []
  for (let i = index + 1; i < lines.length; i++) {
    const line = lines[i]
    if (line.trim() === "" || line.trim().startsWith("#")) {
      body.push(line)
      continue
    }
    if (indentOf(line) <= base) break
    body.push(line)
  }
  return body
}

function childBlocks(lines, indent) {
  const blocks = []
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]
    if (indentOf(line) !== indent || !/^ *[A-Za-z0-9_]+:$/.test(line)) continue
    blocks.push({ name: line.trim().slice(0, -1), body: blockAt(lines, i) })
  }
  return blocks
}

function sourcePaths(targetBody) {
  const index = targetBody.findIndex((line) => line.trim() === "sources:")
  if (index < 0) return []
  return blockAt(targetBody, index)
    .filter((line) => line.includes("path:"))
    .map((line) => line.split("path:")[1].trim())
}

function decodeXml(text) {
  return text
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, "&")
}

function parseXml(xml) {
  const tokens = []
  const re = /<(\/?)([\w.-]+)([^>]*?)(\/?)>|([^<]+)/g
  let match
  while ((match = re.exec(xml))) {
    if (match[5] != null) {
      if (match[5].trim() !== "") tokens.push({ type: "text", text: match[5] })
    } else if (match[4] === "/" || match[1] === "") {
      tokens.push({
        type: match[4] === "/" ? "empty" : "open",
        name: match[2],
      })
      if (match[4] !== "/" && match[1] !== "") tokens.push({ type: "close", name: match[2] })
    } else {
      tokens.push({ type: "close", name: match[2] })
    }
  }
  let cursor = 0
  function readNode() {
    const token = tokens[cursor++]
    if (!token || (token.type !== "open" && token.type !== "empty")) {
      throw new Error(`bad xml token ${JSON.stringify(token)}`)
    }
    if (token.type === "empty") return { name: token.name, children: [], text: "" }
    const children = []
    let text = ""
    while (tokens[cursor] && tokens[cursor].type !== "close") {
      if (tokens[cursor].type === "text") text += tokens[cursor++].text
      else children.push(readNode())
    }
    const close = tokens[cursor++]
    if (!close || close.name !== token.name) throw new Error(`unclosed ${token.name}`)
    return { name: token.name, children, text }
  }
  return readNode()
}

function plistValue(node) {
  switch (node.name) {
    case "dict": {
      const value = {}
      for (let i = 0; i < node.children.length; i += 2) {
        value[node.children[i].text.trim()] = plistValue(node.children[i + 1])
      }
      return value
    }
    case "array":
      return node.children.map(plistValue)
    case "true":
      return true
    case "false":
      return false
    case "integer":
      return Number(node.text.trim())
    case "string":
      return decodeXml(node.text)
    default:
      return decodeXml(node.text)
  }
}

function loadPlist(path) {
  const xml = read(path)
    .replace(/^\uFEFF/, "")
    .replace(/<\?xml[\s\S]*?\?>/, "")
    .replace(/<!DOCTYPE[\s\S]*?>/, "")
    .trim()
  const rootNode = parseXml(xml)
  if (rootNode.name !== "plist") throw new Error(`${path} is not a plist`)
  return plistValue(rootNode.children[0])
}

function same(actual, expected, label) {
  const left = JSON.stringify(actual)
  const right = JSON.stringify(expected)
  if (left !== right) fail(`${label}: expected ${right}, got ${left}`)
}

const project = read(join(ios, "project.yml"))
const projectLines = project.split(/\r?\n/)
if (!projectLines.includes('    SWIFT_VERSION: "5.0"')) fail("Swift language mode is not 5.0")
if (/SWIFT_VERSION:\s*"?6/.test(project)) fail("project opts into Swift 6")
if (!projectLines.includes('    IPHONEOS_DEPLOYMENT_TARGET: "17.3"')) {
  fail("deployment target is not 17.3")
}

const targets = childBlocks(
  blockAt(
    projectLines,
    projectLines.findIndex((line) => line === "targets:")
  ),
  2
)
const targetByName = Object.fromEntries(targets.map((target) => [target.name, target]))
for (const name of ["Codeg", "CodegShare", "CodegWidget", "CodegTests"]) {
  if (!targetByName[name]) fail(`missing target ${name}`)
}

const expectedPaths = {
  Codeg: ["App", "Shared", "ActivityShared", "Resources/Assets.xcassets", "Resources/PrivacyInfo.xcprivacy"],
  CodegShare: ["Share", "Shared", "Resources/Assets.xcassets", "Resources/PrivacyInfo.xcprivacy"],
  CodegWidget: ["Widget", "ActivityShared", "Resources/Assets.xcassets", "Resources/PrivacyInfo.xcprivacy"],
  CodegTests: ["Tests"],
}
for (const [name, paths] of Object.entries(expectedPaths)) {
  same(sourcePaths(targetByName[name].body), paths, `${name} sources`)
  if (name !== "CodegTests" && !targetByName[name].body.some((line) => line.includes('deploymentTarget: "17.3"'))) {
    fail(`${name} deployment target is not 17.3`)
  }
}

const bundles = [
  ["Codeg", "app.codeg.mobile", "Codeg"],
  ["CodegShare", "app.codeg.mobile.share", "CodegShare"],
  ["CodegWidget", "app.codeg.mobile.widget", "CodegWidget"],
]
for (const [name, bundleId, product] of bundles) {
  const body = targetByName[name].body.join("\n")
  if (!body.includes(`PRODUCT_BUNDLE_IDENTIFIER: ${bundleId}`)) fail(`${name} bundle id`)
  if (!body.includes(`PRODUCT_NAME: ${product}`)) fail(`${name} product name`)
  if (!body.includes("CODE_SIGN_ENTITLEMENTS: Supporting/AppGroup.entitlements")) {
    fail(`${name} is missing the app group entitlements`)
  }
}
if (!targetByName.Codeg.body.join("\n").includes("codeSign: false")) {
  fail("embedded extensions are still re-signed on copy")
}

const app = loadPlist(join(ios, "App", "Info.plist"))
same(app.CFBundleURLTypes[0].CFBundleURLSchemes, ["codeg"], "url scheme")
if (app.NSAppTransportSecurity.NSAllowsLocalNetworking !== true) fail("local HTTP is not allowed")
if (app.NSAppTransportSecurity.NSAllowsArbitraryLoads !== false) fail("ATS allows arbitrary loads")
if (!app.NSLocalNetworkUsageDescription) fail("missing local network purpose")
if (!app.NSMicrophoneUsageDescription) fail("missing microphone purpose")
if (app.NSSupportsLiveActivities !== true) fail("live activities are off")
same(app.UIBackgroundModes, ["audio"], "background modes")
if (app.LSSupportsOpeningDocumentsInPlace !== false) fail("open-in-place would not copy generic files")
const documentTypes = app.CFBundleDocumentTypes[0].LSItemContentTypes
for (const uti of ["public.item", "public.data", "public.content", "public.image", "public.movie", "public.audio", "public.plain-text"]) {
  if (!documentTypes.includes(uti)) fail(`document type missing ${uti}`)
}

const share = loadPlist(join(ios, "Share", "Info.plist"))
if (share.CFBundleDisplayName !== "Codeg") fail("share sheet name is not Codeg")
const shareExtension = share.NSExtension
if (shareExtension.NSExtensionPointIdentifier !== "com.apple.share-services") fail("share extension point")
if (shareExtension.NSExtensionPrincipalClass !== "ShareViewController") fail("principal class")
const rule = shareExtension.NSExtensionAttributes.NSExtensionActivationRule
if (typeof rule !== "string") fail("activation rule is not a predicate string")
for (const uti of [
  "public.item",
  "public.data",
  "public.content",
  "public.file-url",
  "public.image",
  "public.movie",
  "public.audio",
  "public.plain-text",
  "public.url",
]) {
  if (!rule.includes(uti)) fail(`activation predicate missing ${uti}`)
}
if (!rule.includes("@count > 0")) fail("activation predicate rejects a selection")
if (rule.includes("@count == 1") || rule.includes("TRUEPREDICATE")) fail("activation predicate is not an all-type rule")
if (share.NSAppTransportSecurity.NSAllowsLocalNetworking !== true) fail("share extension blocks local HTTP")

const widget = loadPlist(join(ios, "Widget", "Info.plist"))
if (widget.NSExtension.NSExtensionPointIdentifier !== "com.apple.widgetkit-extension") {
  fail("widget extension point")
}

const entitlements = loadPlist(join(ios, "Supporting", "AppGroup.entitlements"))
same(Object.keys(entitlements), ["com.apple.security.application-groups"], "entitlement keys")
same(entitlements["com.apple.security.application-groups"], ["group.app.codeg.mobile"], "app group")

const privacy = loadPlist(join(ios, "Resources", "PrivacyInfo.xcprivacy"))
if (privacy.NSPrivacyTracking !== false) fail("privacy manifest enables tracking")

const icon = readFileSync(join(ios, "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png"))
if (icon.toString("ascii", 1, 4) !== "PNG") fail("app icon is not a PNG")
if (icon.readUInt32BE(16) !== 1024 || icon.readUInt32BE(20) !== 1024) fail("app icon is not 1024x1024")
const iconCatalog = read(join(ios, "Resources", "Assets.xcassets", "AppIcon.appiconset", "Contents.json"))
if (!iconCatalog.includes("AppIcon-1024.png")) fail("asset catalog does not name the icon")

const swiftFiles = [
  ["App/CodegApp.swift", "@main"],
  ["Share/ShareViewController.swift", "@objc(ShareViewController)"],
  ["Widget/CodegWidgetBundle.swift", "ActivityConfiguration"],
  ["ActivityShared/CodegActivityAttributes.swift", "ActivityAttributes"],
  ["Tests/ProjectConfigurationTests.swift", "NSExtensionPrincipalClass"],
]
const forbidden = ["WKWebView", "WebKit", "AVFoundation", "AVAudioSession", "URLSession"]
for (const [path, needle] of swiftFiles) {
  const source = read(join(ios, path))
  if (!source.includes(needle)) fail(`${path} is missing ${needle}`)
  for (const term of forbidden) {
    if (source.includes(term)) fail(`${path} contains business API ${term}`)
  }
}
if (!read(join(ios, "Widget", "CodegWidgetBundle.swift")).includes("@main")) {
  fail("widget bundle has no entry point")
}

const workflow = read(join(root, ".github", "workflows", "ios.yml"))
const workflowLines = workflow.split(/\r?\n/)
const onIndex = workflowLines.findIndex((line) => line === "on:")
const onBlock = blockAt(workflowLines, onIndex).filter((line) => line.trim() && !line.trim().startsWith("#"))
if (!onBlock.some((line) => line.trim().startsWith("workflow_dispatch:"))) fail("workflow is not manual")
for (const line of onBlock) {
  if (/^(push|pull_request|schedule|release):/.test(line.trim())) fail(`workflow trigger ${line.trim()} is not manual`)
}
for (const needle of ["macos-15", "Xcode_16.4", "ios/scripts/check-ios-config.mjs", "ios/scripts/build-ipa.sh", "actions/upload-artifact@v4"]) {
  if (!workflow.includes(needle)) fail(`workflow missing ${needle}`)
}
if (workflow.includes("action-gh-release") || workflow.includes("gh release")) fail("workflow publishes a release")

const packager = read(join(ios, "scripts", "build-ipa.sh"))
for (const needle of ["CODE_SIGNING_ALLOWED=NO", "generic/platform=iOS", "Codeg-unsigned.ipa", "Payload", "xcodegen", "ldid -S"]) {
  if (!packager.includes(needle)) fail(`build script missing ${needle}`)
}
if (packager.includes("\r")) fail("build-ipa.sh contains CR")
if (workflow.includes("\r")) fail("ios.yml contains CR")

if (failures.length > 0) {
  for (const message of failures) console.error(`FAIL ${message}`)
  process.exit(1)
}
console.log("iOS project config ok")
