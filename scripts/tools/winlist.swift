// Lists on-screen Wine windows as: id pid x y w h title
import CoreGraphics
import Foundation
let l = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String:Any]]
for w in l where (w["kCGWindowOwnerName"] as? String ?? "").range(of: "^(wine|SolidWorks)$", options: .regularExpression) != nil {
  let b = w["kCGWindowBounds"] as! [String:Any]
  print(w["kCGWindowNumber"]!, w["kCGWindowOwnerPID"]!, b["X"]!, b["Y"]!, b["Width"]!, b["Height"]!, w["kCGWindowName"] ?? "-")
}
