/*
 * Copyright (c) 2026 Gerrit Pape.
 * SPDX-License-Identifier: MIT
 */

#include <EthernetFlow.hpp>

#include <cassert>
#include <functional>

using namespace ethernet_flow;

struct RegisterState {
    std::map<uint32_t, uint32_t> words;
    unsigned writes = 0;
    unsigned shutdowns = 0;
    unsigned destroyed = 0;
    std::weak_ptr<MacCore> core;
    bool core_alive_on_destroy = false;
};

class MemoryRegisters : public Registers {
public:
    explicit MemoryRegisters(std::shared_ptr<RegisterState> state) : state_(std::move(state)) {}
    ~MemoryRegisters() override
    {
        state_->core_alive_on_destroy = !state_->core.expired();
        ++state_->destroyed;
    }
    uint32_t read(uint32_t address) override { return state_->words[address]; }
    void write(uint32_t address, uint32_t value) override
    {
        ++state_->writes;
        state_->words[address] = value;
    }
    void request_shutdown() override { ++state_->shutdowns; }

private:
    std::shared_ptr<RegisterState> state_;
};

std::shared_ptr<RegisterState> common_registers(MacKind kind = MacKind::cmac_usplus, uint32_t version = 1)
{
    auto state = std::make_shared<RegisterState>();
    state->words[ID_ADDRESS] = KERNEL_ID;
    state->words[VERSION_ADDRESS] = version;
    state->words[MAC_INFO_ADDRESS] = uint32_t(kind);
    state->words[LAYOUT_ADDRESS] = COUNTER_WORDS << 16;
    return state;
}

template<typename Exception> void expect_exception(const std::function<void()> &operation)
{
    bool caught = false;
    try {
        operation();
    } catch (const Exception &) {
        caught = true;
    }
    assert(caught);
}

void native_ports_share_core_ownership()
{
    auto native = std::make_shared<RegisterState>();
    auto core = std::make_shared<MacCore>(MacKind::dcmac, 1, std::make_unique<MemoryRegisters>(native));
    std::weak_ptr<MacCore> lifetime = core;
    {
        auto physical2 = MacPort::from_backend_info(core, 0x102);
        core.reset();
        {
            auto physical3 = MacPort::from_backend_info(physical2.core(), 0x100);
            assert(physical2.native_port() == 2);
            assert(physical3.native_port() == 0);
            assert(physical2.core() == physical3.core());
            assert(&physical2.core()->registers() == &physical3.core()->registers());
        }
        assert(!lifetime.expired());
        assert(native->destroyed == 0);
        assert(native->writes == 0);
        assert(native->shutdowns == 0);
    }
    assert(lifetime.expired());
    assert(native->destroyed == 1);
    assert(native->writes == 0);
    assert(native->shutdowns == 0);
}

void invalid_native_mappings_are_rejected()
{
    auto native = std::make_shared<RegisterState>();
    auto core = std::make_shared<MacCore>(MacKind::dcmac, 1, std::make_unique<MemoryRegisters>(native));
    expect_exception<std::invalid_argument>([&] { MacPort::from_backend_info(core, 2); });
    expect_exception<std::invalid_argument>([&] { MacPort(core, 6); });
    expect_exception<std::invalid_argument>([] { MacPort(nullptr, 0); });
    expect_exception<std::invalid_argument>([] { MacCore(MacKind::dcmac, 0, nullptr); });
    auto cmac = std::make_shared<MacCore>(MacKind::cmac_usplus, 0, std::make_unique<MemoryRegisters>(native));
    expect_exception<std::invalid_argument>([&] { MacPort(cmac, 1); });
    expect_exception<std::invalid_argument>([&] { MacPort::from_backend_info(cmac, 0); });
}

void port_moves_preserve_the_binding_and_release_previous_ownership()
{
    auto native = std::make_shared<RegisterState>();
    auto common = common_registers();
    auto core = std::make_shared<MacCore>(MacKind::cmac_usplus, 7, std::make_unique<MemoryRegisters>(native));
    common->core = core;
    std::weak_ptr<MacCore> lifetime = core;
    {
        EthernetFlow source(std::make_unique<MemoryRegisters>(common), 3, MacPort(core, 0));
        core.reset();
        EthernetFlow moved(std::move(source));
        assert(moved.port() == 3);
        assert(moved.mac_port()->core()->index() == 7);
        auto replaced = common_registers();
        EthernetFlow target(std::make_unique<MemoryRegisters>(replaced), 1);
        target = std::move(moved);
        assert(replaced->shutdowns == 1);
        assert(replaced->destroyed == 1);
        assert(target.port() == 3);
        assert(target.mac_port()->native_port() == 0);
        assert(common->shutdowns == 0);
        target.reset_core();
        assert(common->writes == 2);
        assert(native->writes == 0);
        assert(!lifetime.expired());
    }
    assert(common->shutdowns == 1);
    assert(common->core_alive_on_destroy);
    assert(lifetime.expired());
    assert(native->shutdowns == 0);
}

void legacy_ports_keep_independent_registers()
{
    auto common0 = common_registers();
    auto common1 = common_registers();
    EthernetFlow port0(std::make_unique<MemoryRegisters>(common0), 0);
    EthernetFlow port1(std::make_unique<MemoryRegisters>(common1), 1);
    assert(!port0.mac_port());
    assert(!port1.mac_port());
    port0.set_broadcast(true);
    assert(common0->writes == 1);
    assert(common1->writes == 0);
}

void unsupported_control_layouts_are_rejected_without_writes()
{
    auto native = std::make_shared<RegisterState>();
    auto common = common_registers(MacKind::dcmac, 2);
    auto core = std::make_shared<MacCore>(MacKind::dcmac, 0, std::make_unique<MemoryRegisters>(native));
    expect_exception<std::runtime_error>([&] {
        EthernetFlow port(std::make_unique<MemoryRegisters>(common), 0, MacPort(core, 0));
    });
    assert(common->writes == 0);
    assert(native->writes == 0);
    expect_exception<std::invalid_argument>([&] {
        EthernetFlow port(std::make_unique<MemoryRegisters>(common_registers()), 0, MacPort(core, 0));
    });
    expect_exception<std::invalid_argument>([] { EthernetFlow port(nullptr, 0); });
}

int main()
{
    native_ports_share_core_ownership();
    invalid_native_mappings_are_rejected();
    port_moves_preserve_the_binding_and_release_previous_ownership();
    legacy_ports_keep_independent_registers();
    unsupported_control_layouts_are_rejected_without_writes();
    std::cout << "PASS: host port ownership and register isolation\n";
}
