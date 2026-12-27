import Foundation
import SwiptermKit

do {
    try USBHost.runHelper(listenerFD: 3, commandFD: 4)
} catch {
    let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(EXIT_FAILURE)
}
