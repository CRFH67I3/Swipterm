import Foundation
import SwiptermKit

do {
    try USBHost.runHelper(listenerFD: 3, commandFD: 4)
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
