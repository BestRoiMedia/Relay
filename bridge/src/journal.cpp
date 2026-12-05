#include <relay/bridge/journal.hpp>
#include <relay/bridge/registration.hpp>

#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <fstream>
#include <sys/stat.h>
#include <unistd.h>

namespace relay::bridge {

EventJournal::EventJournal(std::filesystem::path journal_path, size_t max_retained)
    : journal_path_(std::move(journal_path)),
      max_retained_(max_retained == 0 ? 1 : max_retained) {}

std::string EventJournal::extract_dedup_key(const relay::core::EventEnvelope& env) {
    if (env.payload.is_object()) {
        if (auto it = env.payload.find("sourceEventId"); it != env.payload.end() && it->is_string()) {
            return it->get<std::string>();
        }
    }
    return {};
}

bool EventJournal::open_or_load(std::string* error) {
    std::lock_guard<std::mutex> lock(mutex_);
    events_.clear();
    seen_event_ids_.clear();
    seen_source_ids_.clear();
    last_seq_ = 0;
    earliest_available_seq_ = 1;
    total_ingested_ = 0;

    std::error_code ec;
    if (!journal_path_.parent_path().empty()) {
        std::filesystem::create_directories(journal_path_.parent_path(), ec);
    }

    if (!std::filesystem::exists(journal_path_, ec)) {
        int fd = ::open(journal_path_.c_str(), O_WRONLY | O_CREAT, 0600);
        if (fd < 0) {
            if (error) *error = std::string("Failed to create journal: ") + std::strerror(errno);
            return false;
        }
        (void)::fchmod(fd, 0600);
        ::close(fd);
        return true;
    }

    std::ifstream in(journal_path_);
    if (!in.is_open()) {
        if (error) *error = "Failed to open existing journal";
        return false;
    }

    std::string line;
    while (std::getline(in, line)) {
        if (line.empty()) continue;
        try {
            auto j = nlohmann::json::parse(line);
            if (j.is_object() && j.value("_journalHeader", false)) {
                earliest_available_seq_ = j.value("earliestSeq", int64_t{1});
                last_seq_ = j.value("lastSeq", int64_t{0});
                total_ingested_ = j.value("totalIngested", size_t{0});
                continue;
            }
        } catch (...) {
            continue;
        }

        if (auto env = relay::core::parse_ndjson_line(line)) {
            if (env->seq > last_seq_) {
                last_seq_ = env->seq;
            }
            if (!env->event_id.empty()) {
                seen_event_ids_.insert(env->event_id);
            }
            std::string src_id = extract_dedup_key(*env);
            if (!src_id.empty()) {
                seen_source_ids_.insert(src_id);
            }
            events_.push_back(std::move(*env));
            if (total_ingested_ < events_.size()) {
                total_ingested_ = events_.size();
            }
        }
    }

    if (events_.size() > max_retained_) {
        while (events_.size() > max_retained_) {
            events_.pop_front();
        }
        earliest_available_seq_ = events_.front().seq;
        rewrite_compacted_locked(error);
    }
    return true;
}

EventJournal::AppendResult EventJournal::append(relay::core::EventEnvelope envelope) {
    std::lock_guard<std::mutex> lock(mutex_);
    AppendResult res;

    if (!envelope.event_id.empty() && seen_event_ids_.count(envelope.event_id) > 0) {
        res.accepted = true;
        res.deduplicated = true;
        res.seq = last_seq_;
        res.envelope = std::move(envelope);
        return res;
    }

    std::string src_id = extract_dedup_key(envelope);
    if (!src_id.empty() && seen_source_ids_.count(src_id) > 0) {
        res.accepted = true;
        res.deduplicated = true;
        res.seq = last_seq_;
        res.envelope = std::move(envelope);
        return res;
    }

    if (envelope.observed_at.empty()) {
        envelope.observed_at = current_iso8601_utc();
    }
    if (envelope.event_id.empty()) {
        envelope.event_id = "ev-" + generate_uuid_v4();
    }

    envelope.seq = ++last_seq_;
    ++total_ingested_;

    seen_event_ids_.insert(envelope.event_id);
    if (!src_id.empty()) {
        seen_source_ids_.insert(src_id);
    }

    events_.push_back(envelope);

    if (events_.size() > max_retained_) {
        while (events_.size() > max_retained_) {
            if (!events_.front().event_id.empty() && seen_event_ids_.size() > max_retained_ * 2) {
                seen_event_ids_.erase(events_.front().event_id);
            }
            events_.pop_front();
        }
        earliest_available_seq_ = events_.front().seq;
        rewrite_compacted_locked();
    } else {
        nlohmann::json j = envelope;
        append_line_locked(j.dump());
    }

    res.accepted = true;
    res.deduplicated = false;
    res.seq = envelope.seq;
    res.envelope = std::move(envelope);
    return res;
}

EventJournal::ReplayResult EventJournal::replay_after(int64_t after_seq) const {
    std::lock_guard<std::mutex> lock(mutex_);
    ReplayResult res;

    if (earliest_available_seq_ > 1 && after_seq < earliest_available_seq_ - 1) {
        res.gap = relay::core::SequenceGap{after_seq + 1, earliest_available_seq_ - 1};
    }

    for (const auto& ev : events_) {
        if (ev.seq > after_seq) {
            res.events.push_back(ev);
        }
    }
    return res;
}

int64_t EventJournal::last_seq() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return last_seq_;
}

int64_t EventJournal::earliest_available_seq() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return earliest_available_seq_;
}

size_t EventJournal::retained_count() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return events_.size();
}

size_t EventJournal::total_ingested() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return total_ingested_;
}

bool EventJournal::append_line_locked(const std::string& line, std::string* error) {
    int fd = ::open(journal_path_.c_str(), O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd < 0) {
        if (error) *error = std::string("Failed to open journal for append: ") + std::strerror(errno);
        return false;
    }
    std::string payload = line + "\n";
    size_t written = 0;
    while (written < payload.size()) {
        ssize_t n = ::write(fd, payload.data() + written, payload.size() - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (error) *error = std::string("Journal write failed: ") + std::strerror(errno);
            ::close(fd);
            return false;
        }
        written += static_cast<size_t>(n);
    }
    ::close(fd);
    return true;
}

bool EventJournal::rewrite_compacted_locked(std::string* error) {
    std::filesystem::path tmp = journal_path_;
    tmp += ".tmp." + std::to_string(::getpid());

    int fd = ::open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) {
        if (error) *error = std::string("Failed to open compacted journal: ") + std::strerror(errno);
        return false;
    }
    (void)::fchmod(fd, 0600);

    nlohmann::json header{
        {"_journalHeader", true},
        {"earliestSeq", earliest_available_seq_},
        {"lastSeq", last_seq_},
        {"totalIngested", total_ingested_}
    };
    std::string buf = header.dump() + "\n";
    for (const auto& ev : events_) {
        nlohmann::json j = ev;
        buf += j.dump();
        buf += "\n";
    }

    size_t written = 0;
    while (written < buf.size()) {
        ssize_t n = ::write(fd, buf.data() + written, buf.size() - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (error) *error = std::string("Compacted journal write failed: ") + std::strerror(errno);
            ::close(fd);
            ::unlink(tmp.c_str());
            return false;
        }
        written += static_cast<size_t>(n);
    }
    ::close(fd);

    if (::rename(tmp.c_str(), journal_path_.c_str()) != 0) {
        if (error) *error = std::string("Compacted journal rename failed: ") + std::strerror(errno);
        ::unlink(tmp.c_str());
        return false;
    }
    return true;
}

} // namespace relay::bridge
