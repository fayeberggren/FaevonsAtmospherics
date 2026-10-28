package dev.faevon.atmospherics;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

// One low-priority daemon thread for work that needs no GL context: building the star field and analysing
// light-pollution snapshots. The render thread only uploads or reads the results.
final class Worker {
    static final ExecutorService EXECUTOR = Executors.newSingleThreadExecutor(task -> {
        Thread thread = new Thread(task, "Faevon's Atmospherics worker");
        thread.setDaemon(true);
        thread.setPriority(Thread.MIN_PRIORITY);
        return thread;
    });

    private Worker() {
    }
}
