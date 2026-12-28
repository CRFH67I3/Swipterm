import Foundation
import SwiptermKit

do {
    try USBHost.runHelper(listenerFD: 3, commandFD: 4)
} catch {
    FileHandle.standardError.write(Data("USBHost.runHelper: \(error.diagnosticMessage)\n".utf8))
    exit(EXIT_FAILURE)
}
