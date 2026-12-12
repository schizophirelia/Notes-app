import 'package:flutter/widgets.dart';

/// One icon family (Phosphor Icons, MIT, fonts in assets/fonts/phosphor) for
/// the whole app, so every screen shares the same stroke weight and corner
/// style. The fonts are bundled directly because the phosphor_flutter package
/// no longer compiles on current Flutter. Screens ask for icons by meaning
/// here, never by glyph name.
abstract final class AppIcons {
  // Library
  static const logo = IconData(0xe34e, fontFamily: 'PhosphorFill'); // notebook
  static const allNotebooks = IconData(0xe464, fontFamily: 'PhosphorRegular'); // squaresFour
  static const favorites = IconData(0xe46a, fontFamily: 'PhosphorRegular'); // star
  static const recent = IconData(0xe1a0, fontFamily: 'PhosphorRegular'); // clockCounterClockwise
  static const folder = IconData(0xe25a, fontFamily: 'PhosphorFill'); // folderSimple
  static const folderOpen = IconData(0xe256, fontFamily: 'PhosphorFill'); // folderOpen
  static const newFolder = IconData(0xe258, fontFamily: 'PhosphorRegular'); // folderPlus
  static const home = IconData(0xe2c2, fontFamily: 'PhosphorRegular'); // house
  static const search = IconData(0xe30c, fontFamily: 'PhosphorRegular'); // magnifyingGlass
  static const close = IconData(0xe4f6, fontFamily: 'PhosphorBold'); // x
  static const add = IconData(0xe3d4, fontFamily: 'PhosphorBold'); // plus
  static const more = IconData(0xe1fe, fontFamily: 'PhosphorBold'); // dotsThree
  static const pdf = IconData(0xe702, fontFamily: 'PhosphorRegular'); // filePdf
  static const chevron = IconData(0xe13a, fontFamily: 'PhosphorBold'); // caretRight
  static const emptyShelf = IconData(0xe758, fontFamily: 'PhosphorRegular'); // books

  // Notebook
  static const undo = IconData(0xe08a, fontFamily: 'PhosphorBold'); // arrowUUpLeft
  static const redo = IconData(0xe08c, fontFamily: 'PhosphorBold'); // arrowUUpRight
  static const fingersDraw = IconData(0xe57e, fontFamily: 'PhosphorRegular'); // handPalm
  static const stylusOnly = IconData(0xe3ac, fontFamily: 'PhosphorFill'); // penNib
  static const design = IconData(0xe6c8, fontFamily: 'PhosphorRegular'); // palette
  static const insert = IconData(0xed4a, fontFamily: 'PhosphorRegular'); // plusSquare
  static const layout = IconData(0xe6d6, fontFamily: 'PhosphorRegular'); // layout
  static const camera = IconData(0xe10e, fontFamily: 'PhosphorRegular'); // camera
  static const photo = IconData(0xe2ca, fontFamily: 'PhosphorRegular'); // image
  static const dragGrip = IconData(0xeae2, fontFamily: 'PhosphorBold'); // dotsSixVertical
  static const delete = IconData(0xe4a6, fontFamily: 'PhosphorRegular'); // trash
  static const collapse = IconData(0xe09a, fontFamily: 'PhosphorBold'); // arrowsIn
  static const expand = IconData(0xe0a2, fontFamily: 'PhosphorBold'); // arrowsOut
  static const fitWidth = IconData(0xe626, fontFamily: 'PhosphorRegular'); // frameCorners
  static const pageUp = IconData(0xe13c, fontFamily: 'PhosphorBold'); // caretUp
  static const pageDown = IconData(0xe136, fontFamily: 'PhosphorBold'); // caretDown
  static const moreSpace = IconData(0xe536, fontFamily: 'PhosphorRegular'); // arrowsOutLineVertical
  static const portrait = IconData(0xe230, fontFamily: 'PhosphorRegular'); // file
  static const landscape = IconData(0xe3f0, fontFamily: 'PhosphorRegular'); // rectangle

  // Features
  static const sidebar = IconData(0xec24, fontFamily: 'PhosphorRegular'); // sidebarSimple
  static const share = IconData(0xeaf0, fontFamily: 'PhosphorRegular'); // export
  static const mic = IconData(0xe326, fontFamily: 'PhosphorRegular'); // microphone
  static const micOn = IconData(0xe326, fontFamily: 'PhosphorFill'); // microphone
  static const stop = IconData(0xe46c, fontFamily: 'PhosphorFill'); // stop
  static const play = IconData(0xe3d0, fontFamily: 'PhosphorFill'); // play
  static const pause = IconData(0xe39e, fontFamily: 'PhosphorFill'); // pause
  static const study = IconData(0xe0f8, fontFamily: 'PhosphorRegular'); // cards
  static const bookmark = IconData(0xe0ea, fontFamily: 'PhosphorRegular'); // bookmarkSimple
  static const bookmarked = IconData(0xe0ea, fontFamily: 'PhosphorFill'); // bookmarkSimple
  static const copy = IconData(0xe1ca, fontFamily: 'PhosphorRegular'); // copy
  static const cut = IconData(0xeae0, fontFamily: 'PhosphorRegular'); // scissors
  static const paste = IconData(0xe198, fontFamily: 'PhosphorRegular'); // clipboardText
  static const duplicate = IconData(0xe1cc, fontFamily: 'PhosphorRegular'); // copySimple
  static const link = IconData(0xe2e2, fontFamily: 'PhosphorRegular'); // link
  static const ruler = IconData(0xe6b8, fontFamily: 'PhosphorRegular'); // ruler
  static const shapes = IconData(0xec5e, fontFamily: 'PhosphorRegular'); // shapes
  static const zoomWindow = IconData(0xe310, fontFamily: 'PhosphorRegular'); // magnifyingGlassPlus
  static const split = IconData(0xe546, fontFamily: 'PhosphorRegular'); // columns
  static const sticker = IconData(0xe5ac, fontFamily: 'PhosphorRegular'); // sticker
  static const template = IconData(0xea24, fontFamily: 'PhosphorRegular'); // fileImage
  static const backup = IconData(0xe1ae, fontFamily: 'PhosphorRegular'); // cloudArrowUp
  static const cloudSync = IconData(0xe1b0, fontFamily: 'PhosphorRegular'); // cloudCheck
  static const globe = IconData(0xe288, fontFamily: 'PhosphorRegular'); // globe
  static const syncNow = IconData(0xe094, fontFamily: 'PhosphorRegular'); // arrowsClockwise
  static const restore = IconData(0xe1ac, fontFamily: 'PhosphorRegular'); // cloudArrowDown
  static const outline = IconData(0xe2f2, fontFamily: 'PhosphorRegular'); // listBullets
  static const next = IconData(0xe06c, fontFamily: 'PhosphorBold'); // arrowRight
  static const back = IconData(0xe058, fontFamily: 'PhosphorBold'); // arrowLeft
  static const check = IconData(0xe182, fontFamily: 'PhosphorBold'); // check
  static const reveal = IconData(0xe220, fontFamily: 'PhosphorRegular'); // eye
  static const hide = IconData(0xe224, fontFamily: 'PhosphorRegular'); // eyeSlash
  static const audio = IconData(0xe802, fontFamily: 'PhosphorRegular'); // waveform
  static const moveTo = IconData(0xe0a6, fontFamily: 'PhosphorRegular'); // arrowsOutSimple
  static const palette2 = IconData(0xe566, fontFamily: 'PhosphorRegular'); // dropHalf
  static const plusCircle = IconData(0xe3d6, fontFamily: 'PhosphorRegular'); // plusCircle
  static const headphones = IconData(0xe2a6, fontFamily: 'PhosphorRegular'); // headphones
  static const rename = IconData(0xe6ee, fontFamily: 'PhosphorRegular'); // textAa
  static const pageRows = IconData(0xe5a2, fontFamily: 'PhosphorRegular'); // rows
  static const lightMode = IconData(0xe472, fontFamily: 'PhosphorRegular'); // sun
  static const darkMode = IconData(0xe330, fontFamily: 'PhosphorRegular'); // moon
  static const systemMode = IconData(0xe18c, fontFamily: 'PhosphorRegular'); // circleHalf
  static const ballpoint = IconData(0xe3aa, fontFamily: 'PhosphorRegular'); // pen
  static const fountain = IconData(0xe3ac, fontFamily: 'PhosphorRegular'); // penNib
  static const pencil = IconData(0xe3b4, fontFamily: 'PhosphorRegular'); // pencilSimple
  static const smoothing = IconData(0xea9a, fontFamily: 'PhosphorRegular'); // waveSine
  static const toText = IconData(0xe48a, fontFamily: 'PhosphorRegular'); // textT
  static const translate = IconData(0xe4a2, fontFamily: 'PhosphorRegular'); // translate
  static const trash = IconData(0xe4a6, fontFamily: 'PhosphorRegular'); // trash
  static const restoreItem = IconData(0xe038, fontFamily: 'PhosphorRegular'); // arrowCounterClockwise
  static const tag = IconData(0xe478, fontFamily: 'PhosphorRegular'); // tag
  static const lock = IconData(0xe2fa, fontFamily: 'PhosphorRegular'); // lock
  static const unlock = IconData(0xe306, fontFamily: 'PhosphorRegular'); // lockOpen
  static const timer = IconData(0xe492, fontFamily: 'PhosphorRegular'); // timer
  static const calendarAdd = IconData(0xe714, fontFamily: 'PhosphorRegular'); // calendarPlus
  static const calendar = IconData(0xe10a, fontFamily: 'PhosphorRegular'); // calendarBlank
  static const checkbox = IconData(0xe186, fontFamily: 'PhosphorRegular'); // checkSquare
  static const scan = IconData(0xebb6, fontFamily: 'PhosphorRegular'); // scan
  static const twoPages = IconData(0xe546, fontFamily: 'PhosphorRegular'); // columns
  static const pageGrid = IconData(0xe464, fontFamily: 'PhosphorRegular'); // squaresFour
  static const bookMode = IconData(0xe0e6, fontFamily: 'PhosphorRegular'); // bookOpen
  static const whiteboard = IconData(0xe5fe, fontFamily: 'PhosphorRegular'); // chalkboardSimple
  static const minimap = IconData(0xe31a, fontFamily: 'PhosphorRegular'); // mapTrifold
  static const fingerprint = IconData(0xe23e, fontFamily: 'PhosphorRegular'); // fingerprint
  static const bold = IconData(0xe5be, fontFamily: 'PhosphorRegular'); // textB
  static const bullets = IconData(0xe2f2, fontFamily: 'PhosphorRegular'); // listBullets
  static const rotate = IconData(0xe036, fontFamily: 'PhosphorRegular'); // arrowClockwise
  static const minus = IconData(0xe32a, fontFamily: 'PhosphorRegular'); // minus
  static const hourglass = IconData(0xe2b2, fontFamily: 'PhosphorRegular'); // hourglass
  static const inbox = IconData(0xe4aa, fontFamily: 'PhosphorRegular'); // tray
  static const download = IconData(0xe20c, fontFamily: 'PhosphorRegular'); // downloadSimple
  static const snip = IconData(0xeae0, fontFamily: 'PhosphorRegular'); // scissors
  static const penSettings = IconData(0xe432, fontFamily: 'PhosphorRegular'); // sliders
  static const inboxNew = IconData(0xe010, fontFamily: 'PhosphorRegular'); // trayArrowDown
  static const touchDraws = IconData(0xec90, fontFamily: 'PhosphorRegular'); // handTap
  static const openOut = IconData(0xe5de, fontFamily: 'PhosphorRegular'); // arrowSquareOut

  // Claude
  static const claude = IconData(0xe6a2, fontFamily: 'PhosphorFill'); // sparkle
  static const claudeLine = IconData(0xe6a2, fontFamily: 'PhosphorRegular'); // sparkle
  static const neaten = IconData(0xe6b6, fontFamily: 'PhosphorRegular'); // magicWand
  static const explain = IconData(0xe74e, fontFamily: 'PhosphorRegular'); // brain
  static const checkWork = IconData(0xe184, fontFamily: 'PhosphorRegular'); // checkCircle
  static const solve = IconData(0xe31e, fontFamily: 'PhosphorRegular'); // mathOperations
  static const cards = IconData(0xee50, fontFamily: 'PhosphorRegular'); // cardsThree
  static const quiz = IconData(0xeadc, fontFamily: 'PhosphorRegular'); // listChecks
  static const practice = IconData(0xe742, fontFamily: 'PhosphorRegular'); // exam
  static const summary = IconData(0xe16e, fontFamily: 'PhosphorRegular'); // chatCircleText
  static const apiKey = IconData(0xe2d6, fontFamily: 'PhosphorRegular'); // key
  static const meter = IconData(0xe628, fontFamily: 'PhosphorRegular'); // gauge
  static const send = IconData(0xe396, fontFamily: 'PhosphorFill'); // paperPlaneRight

  // Round 4
  static const focus = IconData(0xe1d0, fontFamily: 'PhosphorRegular'); // cornersOut
  static const unfocus = IconData(0xe1ce, fontFamily: 'PhosphorRegular'); // cornersIn
  static const caretDown = IconData(0xe136, fontFamily: 'PhosphorBold'); // caretDown
  static const typed = IconData(0xe6ee, fontFamily: 'PhosphorRegular'); // textAa
  static const colour = IconData(0xe6c8, fontFamily: 'PhosphorRegular'); // palette
  static const stats = IconData(0xe150, fontFamily: 'PhosphorRegular'); // chartBar
  static const streak = IconData(0xe242, fontFamily: 'PhosphorFill'); // fire
  static const answerKey = IconData(0xe2d6, fontFamily: 'PhosphorFill'); // key
  static const exam = IconData(0xe62c, fontFamily: 'PhosphorRegular'); // graduationCap
  static const history = IconData(0xe1a0, fontFamily: 'PhosphorRegular'); // clockCounterClockwise
  static const autoSort = IconData(0xe260, fontFamily: 'PhosphorRegular'); // folders
  static const eye = IconData(0xe220, fontFamily: 'PhosphorRegular'); // eye
  static const eyeOff = IconData(0xe224, fontFamily: 'PhosphorRegular'); // eyeSlash
}
