// Background tasks, for `skyroom background-tasks`: each says that it started, then ends in its own way.
import BackgroundTasks
import Foundation

enum Tasks {
  static func register() {
    for id in ["refresh", "cleanup", "slow", "stuck"] {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
        event("task \(id): \(type(of: task))")
        switch id {
        case "slow":
          task.expirationHandler = {
            event("task slow expired")
            task.setTaskCompleted(success: false)
          }
        case "stuck": break
        default: task.setTaskCompleted(success: id == "refresh")
        }
      }
    }
  }

  static func submit() async {
    let requests = [BGAppRefreshTaskRequest(identifier: "refresh"), BGProcessingTaskRequest(identifier: "cleanup"),
                    BGAppRefreshTaskRequest(identifier: "slow"), BGAppRefreshTaskRequest(identifier: "stuck"),
                    BGAppRefreshTaskRequest(identifier: "undeclared")]
    requests[0].earliestBeginDate = Date(timeIntervalSince1970: 4_000_000_000)
    for request in requests {
      do {
        try BGTaskScheduler.shared.submit(request)
      } catch {
        event("no task \(request.identifier): \((error as NSError).code)")
      }
    }
    let pending = await BGTaskScheduler.shared.pendingTaskRequests()
    event("tasks submitted: \(pending.map(\.identifier).sorted())")
  }
}
